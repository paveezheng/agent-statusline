#!/usr/bin/env python3
"""Report the session token total and recent generation speed for the status line.

Prints the compact token total, then a tab and the speed in tokens/second when
the transcript has usable timing.

A transcript only ever grows, so each run parses just the bytes appended since
the last one and keeps the running totals in a small cache keyed by session id.
Any cache that does not line up with the file is discarded and rebuilt from
scratch, so a wrong total is never carried forward.
"""
import json
import os
import re
import sys
from collections import deque
from datetime import datetime

FIELDS = ("input_tokens", "output_tokens", "cache_creation_input_tokens",
          "cache_read_input_tokens")
OUTPUT_INDEX = FIELDS.index("output_tokens")
TPS_WINDOW = 5       # Recent timed replies behind the token-weighted speed.
CACHE_VERSION = 1
GUARD_BYTES = 256    # Tail of the parsed region, re-checked on every reload.


def format_tokens(count):
    """856 -> 856, 9812 -> 9.8K, 239699 -> 240K, 1234567 -> 1.2M."""
    for divisor, unit in ((10**9, "B"), (10**6, "M"), (10**3, "K")):
        value = count / divisor
        if value >= 0.9995:  # 999,600 rounds up to 1.0M, not 1000K.
            return (f"{value:.1f}" if value < 9.95 else f"{value:.0f}") + unit
    return str(count)


def block_times(entry):
    """Return (block end, first-token time or None) in epoch seconds, or None.

    Each content block is its own transcript entry, stamped when the block
    ends. A thinking block also records how long it streamed, so its start is
    when the reply's first token arrived.
    """
    try:
        # Python 3.9's fromisoformat() rejects the trailing "Z".
        end = datetime.fromisoformat(entry["timestamp"].replace("Z", "+00:00")).timestamp()
    except (KeyError, AttributeError, ValueError):
        return None
    thinking_ms = entry.get("thinkingDurationMs")
    if isinstance(thinking_ms, (int, float)) and thinking_ms >= 0:
        return end, end - thinking_ms / 1000
    return end, None


def cache_file(session_id):
    cache_dir = (os.environ.get("STATUSLINE_CACHE_DIR")
                 or os.environ.get("TMPDIR")
                 or "/tmp")
    safe_id = re.sub(r"[^A-Za-z0-9._-]", "_", str(session_id)) or "none"
    return os.path.join(cache_dir, f"claude-statusline-{safe_id}.json")


def load_cache(session_id, path, size, mtime):
    """Return the cached totals, or None if they no longer describe the file.

    Two checks stand between the cache and a wrong number. A transcript
    rewritten to the same length would still leave the offset in range, so a
    changed mtime on an unchanged size counts as a rewrite. And a transcript
    that was rewritten longer keeps the size looking like a plain append, so
    the bytes just before the offset have to still be the ones already read.
    """
    try:
        with open(cache_file(session_id), encoding="utf-8") as handle:
            state = json.load(handle)
        offset = state["offset"]
        guard = state["guard"].encode("latin-1")
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return None
    if state.get("version") != CACHE_VERSION or state.get("path") != path:
        return None
    if not 0 <= offset <= size or offset < len(guard):
        return None
    if offset == size and state.get("mtime") != mtime:
        return None
    try:
        with open(path, "rb") as handle:
            handle.seek(offset - len(guard))
            if handle.read(len(guard)) != guard:
                return None
    except OSError:
        return None
    return state


def new_state(path):
    return {"version": CACHE_VERSION, "path": path, "offset": 0, "guard": "",
            "mtime": None, "total": 0, "last_key": None,
            "last_counts": [0] * len(FIELDS), "last_start": None,
            "last_end": None, "recent": []}


def consume(state, path, session_id):
    """Fold every newly appended assistant entry into the running totals.

    A message id owns a contiguous run of entries, one per content block, so
    only the message being read has to be held open; the previous one is
    settled as soon as a different id shows up.
    """
    total = state["total"]
    last_key = state["last_key"]
    last_counts = state["last_counts"]
    last_start = state["last_start"]
    last_end = state["last_end"]
    recent = deque(state["recent"], maxlen=TPS_WINDOW)
    offset = state["offset"]
    guard = state["guard"].encode("latin-1")

    with open(path, "rb") as handle:
        if offset:
            handle.seek(offset)
        while True:
            raw = handle.readline()
            if not raw:
                break
            try:
                entry = json.loads(raw)
            except ValueError:
                if not raw.endswith(b"\n"):
                    break  # Half-written line: leave it for the next run.
                entry = None  # A damaged line; a full scan would skip it too.
            offset = handle.tell()
            guard = (guard + raw)[-GUARD_BYTES:]
            if not isinstance(entry, dict):
                continue
            if entry.get("type") != "assistant" or entry.get("isSidechain"):
                continue
            entry_session = entry.get("sessionId") or entry.get("session_id")
            if session_id and entry_session and entry_session != session_id:
                continue
            message = entry.get("message") or {}
            usage = message.get("usage") or {}
            key = message.get("id") or entry.get("uuid")
            if not key or not isinstance(usage, dict):
                continue
            if key != last_key:
                total += sum(last_counts)
                if last_start is not None and last_end is not None and last_end > last_start:
                    recent.append([last_counts[OUTPUT_INDEX], last_end - last_start])
                last_key = key
                last_counts = [0] * len(FIELDS)
                last_start = None
                last_end = None
            for index, field in enumerate(FIELDS):
                value = usage.get(field, 0)
                if isinstance(value, (int, float)) and value >= 0:
                    # Streaming blocks repeat usage for the same message ID.
                    last_counts[index] = max(last_counts[index], int(value))
            times = block_times(entry)
            if times:
                end, start = times
                last_end = end if last_end is None else max(last_end, end)
                if start is not None and (last_start is None or start < last_start):
                    last_start = start

    state.update({"offset": offset, "guard": guard.decode("latin-1"),
                  "total": total, "last_key": last_key,
                  "last_counts": last_counts, "last_start": last_start,
                  "last_end": last_end, "recent": list(recent)})
    return state


def save_cache(session_id, state):
    """Swap the cache in atomically; a half-written file would poison the next run."""
    path = cache_file(session_id)
    temp = f"{path}.{os.getpid()}"
    try:
        os.makedirs(os.path.dirname(path) or "/tmp", exist_ok=True)
        with open(temp, "w", encoding="utf-8") as handle:
            json.dump(state, handle)
        os.replace(temp, path)
    except OSError:
        try:
            os.unlink(temp)
        except OSError:
            pass


def generation_tps(state):
    """Token-weighted output speed of the last TPS_WINDOW timed replies.

    Replies without a thinking block have no first-token time and are skipped;
    timing them from the request would fold gateway and prefill latency in.
    """
    recent = list(state["recent"])
    start, end = state["last_start"], state["last_end"]
    if start is not None and end is not None and end > start:
        recent.append([state["last_counts"][OUTPUT_INDEX], end - start])
    recent = recent[-TPS_WINDOW:]
    seconds = sum(duration for _, duration in recent)
    if seconds <= 0:
        return None
    return round(sum(tokens for tokens, _ in recent) / seconds)


def main():
    payload = json.load(sys.stdin)
    path = payload.get("transcript_path")
    if not path:
        return
    session_id = payload.get("session_id")
    state = None
    if session_id:
        stat = os.stat(path)
        state = load_cache(session_id, path, stat.st_size, stat.st_mtime_ns)
    if state is None:
        state = new_state(path)
    consume(state, path, session_id)
    if session_id:
        # Stamped after reading: an append landing in between leaves the size
        # ahead of the offset, which reads as a plain append on the next run.
        state["mtime"] = os.stat(path).st_mtime_ns
        save_cache(session_id, state)
    total = state["total"] + sum(state["last_counts"])
    tps = generation_tps(state)
    print(format_tokens(total) if tps is None else f"{format_tokens(total)}\t{tps}")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, AttributeError):
        pass  # The status line script prints its own placeholder.
