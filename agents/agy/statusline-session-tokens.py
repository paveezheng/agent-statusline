#!/usr/bin/env python3
"""Aggregate total tokens across an Antigravity CLI session and its swarm/subagents.

Reads the AGY statusLine JSON payload from stdin and prints a single integer
representing the combined session + swarm/subagent token total:

    deduped_disk_for_mode + max(in_flight_delta, extra_floor)

where:
    in_flight_delta = max(0, stdin_out - focused_raw_non_canceled_out)
    extra_floor     = max(0, stdin_total - focused_raw_disk_for_mode)

If no conversation ID can be resolved (from payload or transcript_path) or no
transcript exists on disk for the coordinator or any discovered worker/subagent,
prints nothing (exit 0) so statusline.sh keeps its stdin fallback.

Features:
- Resolves swarm workers back to their coordinator root via
  .system_generated/messages/*.json (sourceMetadata.rootConversationId), sharing
  one warm cache keyed by root_cid across coordinator and worker views.
- Cycle-safe unbounded BFS over swarm/members.json and subagents/*.json.
- Incremental byte-offset parsing with 256-byte tail guard and (ino, size,
  mtime_ns) validation; handles half-written lines and rewrite/truncation.
- Cross-member fork history deduplication seeded with coordinator first.
- Supports STATUSLINE_TOKEN_MODE=nocache without invalidating the shared cache.
"""
import json
import math
import os
import re
import stat
import sys
from collections import deque

CACHE_VERSION = 2
GUARD_BYTES = 256
ROW_TYPES = frozenset(("PLANNER_RESPONSE", "CHECKPOINT"))
TOKEN_FIELDS = (
    "input_tokens",
    "cache_read_tokens",
    "cache_write_tokens",
    "cache_creation_input_tokens",
    "output_tokens",
)
# Fast pre-filter markers for complete JSONL lines (bytes).
_TYPE_MARKERS = (b"PLANNER_RESPONSE", b"CHECKPOINT", b"\\u")


def _nonneg_int(value):
    """Return a non-negative int for finite numeric inputs, else 0."""
    if isinstance(value, bool):
        return 0
    if isinstance(value, int):
        return value if value > 0 else 0
    if isinstance(value, float):
        return int(value) if math.isfinite(value) and value > 0 else 0
    return 0


def _is_safe_id(cid):
    """Reject empty or path-traversing conversation IDs."""
    return (
        isinstance(cid, str)
        and bool(cid)
        and "/" not in cid
        and "\\" not in cid
        and "\x00" not in cid
        and cid not in (".", "..")
    )


def _parse_transcript_path(transcript_path):
    """Derive (brain_dir, cid) from <brain_root>/<cid>/.system_generated/logs/<file>.jsonl."""
    if not isinstance(transcript_path, str) or not transcript_path.strip():
        return None, None
    expanded = os.path.expanduser(transcript_path.strip()).rstrip("/")
    parts = expanded.split("/")
    if (
        len(parts) >= 4
        and parts[-1].endswith(".jsonl")
        and parts[-2] == "logs"
        and parts[-3] == ".system_generated"
    ):
        cid = parts[-4]
        if _is_safe_id(cid):
            brain_root = "/".join(parts[:-4])
            if expanded.startswith("/") and not brain_root:
                brain_root = "/"
            return (brain_root or None), cid
    return None, None


def _brain_dir(derived_brain_dir=None):
    """Resolve brain dir: AGY_BRAIN_DIR -> STATUSLINE_AGY_BRAIN_DIR -> AGY_DATA_DIR/brain -> transcript_path -> default."""
    env_brain = os.environ.get("AGY_BRAIN_DIR")
    if env_brain:
        return os.path.expanduser(env_brain).rstrip("/") or "/"
    env_legacy = os.environ.get("STATUSLINE_AGY_BRAIN_DIR")
    if env_legacy:
        return os.path.expanduser(env_legacy).rstrip("/") or "/"
    env_data = os.environ.get("AGY_DATA_DIR")
    if env_data:
        return os.path.join(os.path.expanduser(env_data), "brain")
    if derived_brain_dir:
        return derived_brain_dir.rstrip("/") or "/"
    return os.path.join(os.path.expanduser("~"), ".gemini", "antigravity-cli", "brain")


def _cache_dir():
    return (
        os.environ.get("STATUSLINE_CACHE_DIR")
        or os.environ.get("STATUSLINE_STATE_DIR")
        or os.environ.get("TMPDIR")
        or "/tmp"
    )


def _safe_cache_key(cid):
    return re.sub(r"[^A-Za-z0-9._-]", "_", str(cid)) or "none"


def _cache_file(root_cid):
    return os.path.join(_cache_dir(), f"agy-statusline-tokens-{_safe_cache_key(root_cid)}.json")


def _root_cache_file(focused_cid):
    return os.path.join(_cache_dir(), f"agy-statusline-root-{_safe_cache_key(focused_cid)}.json")


def _stat_sig(path):
    """Return [st_ino, st_size, st_mtime_ns] for regular file path, or None."""
    try:
        st = os.stat(path)
        if not stat.S_ISREG(st.st_mode):
            return None
        return [st.st_ino, st.st_size, st.st_mtime_ns]
    except OSError:
        return None


def _dir_sig(path):
    """Return [st_ino, st_size, st_mtime_ns] if path is a directory, else None."""
    try:
        st = os.stat(path)
        if not stat.S_ISDIR(st.st_mode):
            return None
        return [st.st_ino, st.st_size, st.st_mtime_ns]
    except OSError:
        return None


def _read_message_roots(brain_dir, cid):
    """Read candidate rootConversationId values from <cid>/.system_generated/messages/*.json."""
    msg_dir = os.path.join(brain_dir, cid, ".system_generated", "messages")
    try:
        entries = sorted(os.listdir(msg_dir))
    except OSError:
        return []
    candidates = []
    seen = set()
    for fn in entries:
        if not fn.endswith(".json") or fn == "read.json":
            continue
        path = os.path.join(msg_dir, fn)
        try:
            with open(path, encoding="utf-8") as handle:
                data = json.load(handle)
        except (OSError, ValueError, TypeError):
            continue
        if not isinstance(data, dict):
            continue
        sm = data.get("sourceMetadata")
        if not isinstance(sm, dict):
            sm = data.get("source_metadata")
        if not isinstance(sm, dict):
            continue
        cand = sm.get("rootConversationId") or sm.get("root_conversation_id")
        if _is_safe_id(cand) and cand != cid and cand not in seen:
            seen.add(cand)
            candidates.append(cand)
    return candidates


def _load_cached_root(brain_dir, focused_cid):
    """Validate cached worker -> coordinator root pointer via stat checks only."""
    path = _root_cache_file(focused_cid)
    try:
        with open(path, encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError, TypeError):
        return None
    if (
        not isinstance(state, dict)
        or state.get("version") != CACHE_VERSION
        or state.get("brain_dir") != brain_dir
        or state.get("focused_cid") != focused_cid
        or not _is_safe_id(state.get("root_cid"))
        or not isinstance(state.get("hops"), list)
        or not state["hops"]
    ):
        return None
    for hop in state["hops"]:
        if not isinstance(hop, list) or len(hop) != 3:
            return None
        h_cid, h_mp, h_msg = hop
        if not _is_safe_id(h_cid):
            return None
        sg_dir = os.path.join(brain_dir, h_cid, ".system_generated")
        if _stat_sig(os.path.join(sg_dir, "swarm", "members.json")) != h_mp:
            return None
        if h_mp is None and _dir_sig(os.path.join(sg_dir, "messages")) != h_msg:
            return None
    return state["root_cid"]


def _save_json_atomic(path, state):
    """Write JSON atomically via pid-scoped temp file + os.replace."""
    temp = f"{path}.{os.getpid()}"
    try:
        os.makedirs(os.path.dirname(path) or "/tmp", exist_ok=True)
        with open(temp, "w", encoding="utf-8") as handle:
            json.dump(state, handle, separators=(",", ":"))
        os.replace(temp, path)
    except OSError:
        try:
            os.unlink(temp)
        except OSError:
            pass


def _resolve_root_cid(brain_dir, focused_cid):
    """Resolve focused_cid to its swarm/subagent root coordinator (cycle-safe).

    Coordinators (having swarm/members.json) short-circuit immediately without
    scanning messages/. Worker -> root resolutions are cached by messages/ dir
    stat so warm-idle worker repaints perform 0 messages/*.json reads.
    """
    focused_sg = os.path.join(brain_dir, focused_cid, ".system_generated")
    # Fast path 1: focused conversation is itself a swarm coordinator.
    if _stat_sig(os.path.join(focused_sg, "swarm", "members.json")) is not None:
        return focused_cid

    # Fast path 2: no messages/ dir -> cannot resolve to a parent coordinator.
    if _dir_sig(os.path.join(focused_sg, "messages")) is None:
        return focused_cid

    # Fast path 3: cached worker -> root pointer still valid.
    cached_root = _load_cached_root(brain_dir, focused_cid)
    if cached_root is not None:
        return cached_root

    cur = focused_cid
    seen = {focused_cid}
    hops = []
    hit_cycle = False

    while True:
        sg_dir = os.path.join(brain_dir, cur, ".system_generated")
        mp_sig = _stat_sig(os.path.join(sg_dir, "swarm", "members.json"))
        if mp_sig is not None:
            hops.append([cur, mp_sig, None])
            break
        msg_sig = _dir_sig(os.path.join(sg_dir, "messages"))
        hops.append([cur, None, msg_sig])
        if msg_sig is None:
            break
        cands = _read_message_roots(brain_dir, cur)
        next_cid = None
        fallback_cid = None
        saw_seen_cand = False
        for cand in cands:
            if cand in seen:
                saw_seen_cand = True
                continue
            cand_sg = os.path.join(brain_dir, cand, ".system_generated")
            if _stat_sig(os.path.join(cand_sg, "swarm", "members.json")) is not None:
                next_cid = cand
                break
            if fallback_cid is None and _dir_sig(cand_sg) is not None:
                fallback_cid = cand
        chosen = next_cid or fallback_cid
        if chosen is None:
            if saw_seen_cand:
                hit_cycle = True
            break
        seen.add(chosen)
        cur = chosen

    # If a pure cycle was encountered without landing on a coordinator/parent
    # that owns members.json or subagents/, fall back cleanly to focused_cid.
    root_cid = cur
    if hit_cycle and root_cid != focused_cid:
        root_sg = os.path.join(brain_dir, root_cid, ".system_generated")
        if (
            _stat_sig(os.path.join(root_sg, "swarm", "members.json")) is None
            and _dir_sig(os.path.join(root_sg, "subagents")) is None
        ):
            root_cid = focused_cid

    _save_json_atomic(
        _root_cache_file(focused_cid),
        {
            "version": CACHE_VERSION,
            "brain_dir": brain_dir,
            "focused_cid": focused_cid,
            "root_cid": root_cid,
            "hops": hops,
        },
    )
    return root_cid


def _resolve_transcript(brain_dir, cid):
    """Return (path, [ino, size, mtime_ns]) for member transcript, or (None, None)."""
    logs_dir = os.path.join(brain_dir, cid, ".system_generated", "logs")
    for filename in ("transcript.jsonl", "transcript_full.jsonl"):
        path = os.path.join(logs_dir, filename)
        sig = _stat_sig(path)
        if sig is not None:
            return path, sig
    return None, None


def _discover_direct_children(brain_dir, cid, root_cid):
    """Read swarm/members.json and subagents/*.json for cid; return ordered child IDs."""
    sg_dir = os.path.join(brain_dir, cid, ".system_generated")
    children = []
    seen = set()

    def _add(wcid):
        if _is_safe_id(wcid) and wcid != root_cid and wcid != cid and wcid not in seen:
            seen.add(wcid)
            children.append(wcid)

    # 1. swarm/members.json (authoritative swarm roster incl. killed & added_by)
    members_path = os.path.join(sg_dir, "swarm", "members.json")
    try:
        with open(members_path, encoding="utf-8") as handle:
            data = json.load(handle)
        members = data.get("members") if isinstance(data, dict) else None
        if isinstance(members, dict):
            for _name, info in sorted(members.items()):
                if not isinstance(info, dict):
                    continue
                if info.get("role") == "coordinator":
                    continue
                _add(info.get("conversation_id"))
    except (OSError, ValueError, TypeError):
        pass

    # 2. subagents/*.json (covers non-swarm invoke_subagent & union with swarm)
    subagents_dir = os.path.join(sg_dir, "subagents")
    try:
        entries = sorted(os.listdir(subagents_dir))
    except OSError:
        entries = ()
    for fn in entries:
        if not fn.endswith(".json"):
            continue
        fallback_id = fn[:-5]
        sub_path = os.path.join(subagents_dir, fn)
        wcid = fallback_id
        try:
            with open(sub_path, encoding="utf-8") as handle:
                sub_data = json.load(handle)
            if isinstance(sub_data, dict):
                cand = sub_data.get("conversationId") or sub_data.get("conversation_id")
                if _is_safe_id(cand):
                    wcid = cand
        except (OSError, ValueError, TypeError):
            pass
        _add(wcid)

    return children


def _discover_graph(brain_dir, root_cid, cached_discovery, ensure_cid=None):
    """Cycle-safe BFS discovery starting at root_cid.

    Coordinator (root_cid) is always index 0. If ensure_cid (e.g. focused worker)
    is absent from root_cid's members.json/subagents/, it is still enqueued and
    scanned so the focused conversation is never omitted.
    """
    ordered_cids = [root_cid]
    visited = {root_cid}
    queue = deque([root_cid])
    new_discovery = {}
    changed = False

    def _run_bfs():
        nonlocal changed
        while queue:
            cid = queue.popleft()
            sg_dir = os.path.join(brain_dir, cid, ".system_generated")
            mp_sig = _stat_sig(os.path.join(sg_dir, "swarm", "members.json"))
            sd_sig = _dir_sig(os.path.join(sg_dir, "subagents"))

            cached = cached_discovery.get(cid) if isinstance(cached_discovery, dict) else None
            if (
                isinstance(cached, dict)
                and cached.get("mp") == mp_sig
                and cached.get("sd") == sd_sig
                and isinstance(cached.get("children"), list)
            ):
                children = cached["children"]
            else:
                children = _discover_direct_children(brain_dir, cid, root_cid)
                changed = True

            new_discovery[cid] = {"mp": mp_sig, "sd": sd_sig, "children": children}
            for child_cid in children:
                if _is_safe_id(child_cid) and child_cid not in visited:
                    visited.add(child_cid)
                    ordered_cids.append(child_cid)
                    queue.append(child_cid)

    _run_bfs()

    if ensure_cid and _is_safe_id(ensure_cid) and ensure_cid not in visited:
        visited.add(ensure_cid)
        ordered_cids.append(ensure_cid)
        queue.append(ensure_cid)
        _run_bfs()

    if not changed and (
        not isinstance(cached_discovery, dict)
        or set(cached_discovery.keys()) != set(new_discovery.keys())
    ):
        changed = True

    return ordered_cids, new_discovery, changed


def _row_dedup_key(row_type, step_index, created_at, vals):
    """Build a compact deterministic dedup digest for non-zero token rows.

    Returns an empty string when both step_index and created_at are absent
    (protects minimal synthetic fixtures without step identity from false
    cross-member collisions; 100% of real AGY rows carry both fields).
    """
    if step_index is None and not created_at:
        return ""
    import hashlib  # Lazy import keeps warm fast path free of OpenSSL init cost.

    key_tuple = (row_type, step_index, created_at, vals[0], vals[1], vals[2], vals[3], vals[4])
    raw = json.dumps(key_tuple, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return hashlib.blake2b(raw, digest_size=12).hexdigest()


def _new_member_state(path):
    return {
        "path": path,
        "ino": None,
        "size": -1,
        "mtime_ns": None,
        "offset": 0,
        "guard": "",
        "raw_total": 0,
        "raw_nocache": 0,
        "raw_out": 0,
        "rows": [],
    }


def _can_resume_member(state, path, sig):
    """Validate whether cached per-member transcript state can incrementally seek."""
    if not isinstance(state, dict) or state.get("path") != path:
        return False
    ino, size, mtime_ns = sig
    if state.get("ino") is not None and state.get("ino") != ino:
        return False
    offset = state.get("offset")
    guard_str = state.get("guard")
    rows = state.get("rows")
    if (
        not isinstance(offset, int)
        or not isinstance(guard_str, str)
        or not isinstance(rows, list)
        or not isinstance(state.get("raw_total"), int)
        or not isinstance(state.get("raw_nocache"), int)
        or not isinstance(state.get("raw_out"), int)
    ):
        return False
    try:
        guard_bytes = guard_str.encode("latin-1")
    except UnicodeEncodeError:
        return False
    if not 0 <= offset <= size or offset < len(guard_bytes):
        return False
    if offset == size and state.get("mtime_ns") != mtime_ns:
        return False
    return True


def _consume_member(state, path, sig):
    """Incrementally parse newly appended JSONL lines for a single member."""
    resumable = _can_resume_member(state, path, sig)
    if resumable:
        offset = state["offset"]
        guard = state["guard"].encode("latin-1")
        raw_total = state["raw_total"]
        raw_nocache = state["raw_nocache"]
        raw_out = state["raw_out"]
        rows = list(state["rows"])
    else:
        offset = 0
        guard = b""
        raw_total = 0
        raw_nocache = 0
        raw_out = 0
        rows = []

    partial_tail = False
    try:
        with open(path, "rb") as handle:
            if offset > 0:
                handle.seek(offset - len(guard))
                if handle.read(len(guard)) != guard:
                    # Tail guard mismatch: transcript was rewritten in place.
                    offset = 0
                    guard = b""
                    raw_total = 0
                    raw_nocache = 0
                    raw_out = 0
                    rows = []
                    handle.seek(0)
            while True:
                raw = handle.readline()
                if not raw:
                    break
                ends_nl = raw.endswith(b"\n")
                # Skip JSON decoding on complete lines that cannot match ROW_TYPES.
                if ends_nl and not any(marker in raw for marker in _TYPE_MARKERS):
                    offset = handle.tell()
                    guard = (guard + raw)[-GUARD_BYTES:]
                    continue
                try:
                    entry = json.loads(raw)
                except ValueError:
                    if not ends_nl:
                        partial_tail = True
                        break  # Half-written line: retry on next run.
                    entry = None
                offset = handle.tell()
                guard = (guard + raw)[-GUARD_BYTES:]
                if not isinstance(entry, dict):
                    continue
                row_type = entry.get("type")
                if row_type not in ROW_TYPES:
                    continue
                if entry.get("status") == "CANCELED":
                    continue
                vals = tuple(_nonneg_int(entry.get(field)) for field in TOKEN_FIELDS)
                row_total = sum(vals)
                if row_total <= 0:
                    continue
                row_nocache = vals[0] + vals[4]
                row_out = vals[4]
                raw_total += row_total
                raw_nocache += row_nocache
                raw_out += row_out
                key_hex = _row_dedup_key(
                    row_type,
                    entry.get("step_index"),
                    entry.get("created_at"),
                    vals,
                )
                rows.append([key_hex, row_total, row_nocache])
    except OSError:
        return None

    sig_after = _stat_sig(path)
    if sig_after is None:
        return None
    ino_after, size_after, mtime_after = sig_after
    # If an append landed mid-read (not a trailing partial line), record offset
    # as size so the next invocation reads the newly appended bytes.
    recorded_size = size_after if (partial_tail or offset >= size_after) else offset
    return {
        "path": path,
        "ino": ino_after,
        "size": recorded_size,
        "mtime_ns": mtime_after,
        "offset": offset,
        "guard": guard.decode("latin-1"),
        "raw_total": raw_total,
        "raw_nocache": raw_nocache,
        "raw_out": raw_out,
        "rows": rows,
    }


def _load_cache(cache_path, brain_dir, root_cid):
    try:
        with open(cache_path, encoding="utf-8") as handle:
            state = json.load(handle)
    except (OSError, ValueError, TypeError):
        return None
    if (
        not isinstance(state, dict)
        or state.get("version") != CACHE_VERSION
        or state.get("brain_dir") != brain_dir
        or state.get("root_cid") != root_cid
        or not isinstance(state.get("ordered_cids"), list)
        or not isinstance(state.get("discovery"), dict)
        or not isinstance(state.get("members"), dict)
    ):
        return None
    return state


def _aggregate_totals(ordered_cids, members_state):
    """Compute (deduped_total, deduped_nocache) across all members.

    Coordinator (index 0) seeds prior_keys FIRST so any worker forked from
    "coordinator" or from another worker has copied pre-fork rows deduplicated
    deterministically.
    """
    prior_keys = set()
    deduped_total = 0
    deduped_nocache = 0

    for cid in ordered_cids:
        m_state = members_state.get(cid)
        if not isinstance(m_state, dict):
            continue
        member_keys = set()
        for item in m_state.get("rows", ()):
            if not isinstance(item, list) or len(item) != 3:
                continue
            key_hex, row_total, row_nocache = item
            if key_hex:
                if key_hex in prior_keys:
                    continue
                member_keys.add(key_hex)
            deduped_total += row_total
            deduped_nocache += row_nocache
        prior_keys.update(member_keys)

    return deduped_total, deduped_nocache


def main():
    raw_input = sys.stdin.read()
    if not raw_input or not raw_input.strip():
        return
    payload = json.loads(raw_input)
    if not isinstance(payload, dict):
        return

    derived_brain, derived_cid = _parse_transcript_path(payload.get("transcript_path"))
    focused_cid = (
        payload.get("conversation_id")
        or payload.get("session_id")
        or derived_cid
        or ""
    )
    if not _is_safe_id(focused_cid):
        return

    cw = payload.get("context_window")
    if isinstance(cw, dict):
        stdin_in = _nonneg_int(cw.get("total_input_tokens"))
        stdin_out = _nonneg_int(cw.get("total_output_tokens"))
    else:
        stdin_in = 0
        stdin_out = 0
    stdin_total = stdin_in + stdin_out

    brain_dir = _brain_dir(derived_brain)
    root_cid = _resolve_root_cid(brain_dir, focused_cid)
    cache_path = _cache_file(root_cid)
    cached = _load_cache(cache_path, brain_dir, root_cid)
    cached_discovery = cached["discovery"] if cached else {}
    cached_members = cached["members"] if cached else {}

    ordered_cids, new_discovery, discovery_changed = _discover_graph(
        brain_dir, root_cid, cached_discovery, ensure_cid=focused_cid
    )

    new_members = {}
    any_member_changed = False

    for cid in ordered_cids:
        path, sig = _resolve_transcript(brain_dir, cid)
        prev = cached_members.get(cid)
        if path is None:
            if prev is not None:
                any_member_changed = True
            continue
        ino, size, mtime_ns = sig
        if (
            isinstance(prev, dict)
            and prev.get("path") == path
            and prev.get("ino") == ino
            and prev.get("size") == size
            and prev.get("mtime_ns") == mtime_ns
            and isinstance(prev.get("rows"), list)
            and isinstance(prev.get("raw_total"), int)
            and isinstance(prev.get("raw_nocache"), int)
            and isinstance(prev.get("raw_out"), int)
        ):
            new_members[cid] = prev
            continue
        updated = _consume_member(prev or _new_member_state(path), path, sig)
        any_member_changed = True
        if updated is not None:
            new_members[cid] = updated

    if not any_member_changed and set(cached_members.keys()) != set(new_members.keys()):
        any_member_changed = True

    if not new_members:
        return

    if (
        cached is not None
        and not discovery_changed
        and not any_member_changed
        and cached.get("ordered_cids") == ordered_cids
        and isinstance(cached.get("deduped_total"), int)
        and isinstance(cached.get("deduped_nocache"), int)
    ):
        deduped_total = cached["deduped_total"]
        deduped_nocache = cached["deduped_nocache"]
    else:
        deduped_total, deduped_nocache = _aggregate_totals(ordered_cids, new_members)
        new_state = {
            "version": CACHE_VERSION,
            "brain_dir": brain_dir,
            "root_cid": root_cid,
            "ordered_cids": ordered_cids,
            "discovery": new_discovery,
            "members": new_members,
            "deduped_total": deduped_total,
            "deduped_nocache": deduped_nocache,
        }
        _save_json_atomic(cache_path, new_state)

    mode = (os.environ.get("STATUSLINE_TOKEN_MODE") or "total").strip().lower()
    focused_state = new_members.get(focused_cid)
    focused_raw_out = focused_state["raw_out"] if isinstance(focused_state, dict) else 0
    if mode == "nocache":
        deduped_for_mode = deduped_nocache
        focused_raw_disk = focused_state["raw_nocache"] if isinstance(focused_state, dict) else 0
    else:
        deduped_for_mode = deduped_total
        focused_raw_disk = focused_state["raw_total"] if isinstance(focused_state, dict) else 0

    in_flight_delta = max(0, stdin_out - focused_raw_out)
    extra_floor = max(0, stdin_total - focused_raw_disk)
    final_total = deduped_for_mode + max(in_flight_delta, extra_floor)
    print(final_total)


if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass
