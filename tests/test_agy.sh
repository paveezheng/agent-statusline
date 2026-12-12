#!/usr/bin/env bash
set -euo pipefail

unset STATUSLINE_TOKEN_MODE AGY_BRAIN_DIR STATUSLINE_AGY_BRAIN_DIR AGY_DATA_DIR \
  STATUSLINE_RIGHT_MARGIN STATUSLINE_NOW_MS STATUSLINE_STATE_DIR STATUSLINE_CACHE_DIR

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/agents/agy/statusline.sh"
HELPER="${ROOT_DIR}/agents/agy/statusline-session-tokens.py"
FIXTURE="${ROOT_DIR}/tests/agy.json"

TMP_STATE_DIR="$(mktemp -d)"
TMP_CACHE_DIR="$(mktemp -d)"
TMP_BRAIN_DIR="$(mktemp -d)"
TMP_TP_BRAIN_DIR="$(mktemp -d)"
TMP_HOME_DIR="$(mktemp -d)"
TMP_NONGIT_DIR="$(mktemp -d "/tmp/agy space test XXXXX")"
TMP_STANDALONE_DIR="$(mktemp -d)"
TMP_BIN_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_STATE_DIR" "$TMP_CACHE_DIR" "$TMP_BRAIN_DIR" "$TMP_TP_BRAIN_DIR" "$TMP_HOME_DIR" "$TMP_NONGIT_DIR" "$TMP_STANDALONE_DIR" "$TMP_BIN_DIR"' EXIT

strip_ansi() {
  sed -E $'s/\x1B\\[[0-9;]*m//g'
}

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    printf 'FAIL [%s]: expected %q in:\n%s\n' "$label" "$needle" "$haystack" >&2
    exit 1
  fi
}

assert_eq() {
  local actual="$1" expected="$2" label="$3"
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL [%s]: expected %q, got %q\n' "$label" "$expected" "$actual" >&2
    exit 1
  fi
}

run_script() {
  local payload="$1"
  local now_ms="${2:-}"
  if [ -n "$now_ms" ]; then
    printf '%s' "$payload" | \
      AGY_BRAIN_DIR="$TMP_BRAIN_DIR" \
      STATUSLINE_STATE_DIR="$TMP_STATE_DIR" \
      STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" \
      STATUSLINE_NOW_MS="$now_ms" \
      HOME="$TMP_HOME_DIR" \
      "$SCRIPT"
  else
    printf '%s' "$payload" | \
      AGY_BRAIN_DIR="$TMP_BRAIN_DIR" \
      STATUSLINE_STATE_DIR="$TMP_STATE_DIR" \
      STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" \
      HOME="$TMP_HOME_DIR" \
      "$SCRIPT"
  fi
}

run_helper() {
  local payload="$1"
  printf '%s' "$payload" | \
    AGY_BRAIN_DIR="$TMP_BRAIN_DIR" \
    STATUSLINE_STATE_DIR="$TMP_STATE_DIR" \
    STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" \
    HOME="$TMP_HOME_DIR" \
    python3 "$HELPER"
}

write_transcript() {
  local cid="$1"
  local filename="${2:-transcript.jsonl}"
  local dir="${TMP_BRAIN_DIR}/${cid}/.system_generated/logs"
  mkdir -p "$dir"
  cat > "${dir}/${filename}"
}

append_transcript() {
  local cid="$1"
  local filename="${2:-transcript.jsonl}"
  local dir="${TMP_BRAIN_DIR}/${cid}/.system_generated/logs"
  mkdir -p "$dir"
  cat >> "${dir}/${filename}"
}

make_restricted_bin() {
  local target_dir="$1"
  local exclude="$2"
  mkdir -p "$target_dir"
  local tool path
  for tool in bash cat jq python3 awk sed mkdir chmod mv rm date id git dirname head; do
    [ "$tool" = "$exclude" ] && continue
    path="$(command -v "$tool" 2>/dev/null || true)"
    [ -n "$path" ] && ln -sf "$path" "${target_dir}/${tool}"
  done
}

echo "[1/17] Fixture payload (wide=140, no disk transcript -> stdin fallback)"
FIXTURE_PAYLOAD="$(sed "s|/home/user|${TMP_HOME_DIR}|g" "$FIXTURE")"
out_fixture="$(run_script "$FIXTURE_PAYLOAD" | strip_ansi)"
assert_contains "$out_fixture" "~/p/agent-statusline" "fixture cwd"
assert_contains "$out_fixture" "main*" "fixture branch"
assert_contains "$out_fixture" "ctx " "fixture ctx"
assert_contains "$out_fixture" "tok 149k" "fixture tok"
assert_contains "$out_fixture" "A 2 S 1 T 1 SB off" "fixture counters"
assert_contains "$out_fixture" "accept-edits Gemini 4 Neon (XHigh)" "fixture right"
[ "${#out_fixture}" -eq 140 ] || {
  printf 'FAIL [fixture width]: expected 140, got %d\n' "${#out_fixture}" >&2
  exit 1
}

echo "[2/17] Empty input / empty JSON / malformed JSON"
for label in "empty-stdin" "empty-obj" "bad-json"; do
  case "$label" in
    empty-stdin) payload="" ;;
    empty-obj) payload="{}" ;;
    bad-json) payload="{invalid" ;;
  esac
  out="$(run_script "$payload" | strip_ansi)"
  assert_contains "$out" "ctx " "$label"
done

echo "[3/17] Non-git directory with spaces"
out_space="$(run_script "{\"cwd\":\"${TMP_NONGIT_DIR}\",\"context_window\":{\"used_percentage\":12.5},\"model\":{\"display_name\":\"Gemini 4\"},\"terminal_width\":120}" | strip_ansi)"
assert_contains "$out_space" "$(basename "$TMP_NONGIT_DIR")" "space dir"

echo "[4/17] Responsive widths (medium=90, narrow=70)"
out_med="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 90/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_med" "╭─ " "medium border top"
assert_contains "$out_med" "╰─ " "medium border bottom"

out_narrow="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 70/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_narrow" "agent-statusline main*" "narrow line1"

echo "[5/17] TPS state machine (placed after SB)"
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1000},"terminal_width":140}' 1000 >/dev/null
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1080},"terminal_width":140}' 2000 >/dev/null
out_tps="$(run_script '{"conversation_id":"test-tps","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' 3000 | strip_ansi)"
assert_contains "$out_tps" "SB off tps 90.0" "tps after SB"

echo "[6/17] Swarm aggregation (alive + killed + monitor + multi-level added_by + cycle safety + coord non-dup)"
CID_SWARM="swarm-coord-1"
mkdir -p "${TMP_BRAIN_DIR}/${CID_SWARM}/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/${CID_SWARM}/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "coordinator": {"conversation_id": "swarm-coord-1", "role": "coordinator"},
    "worker-alive": {"conversation_id": "swarm-w-alive", "role": "worker", "killed": false},
    "worker-killed": {"conversation_id": "swarm-w-killed", "role": "worker", "killed": true},
    "monitor": {"conversation_id": "swarm-w-mon", "role": "monitor", "killed": false},
    "helper-l1": {"conversation_id": "swarm-w-h1", "role": "worker", "added_by": "worker-alive", "killed": false}
  }
}
EOF
# Nested child under helper-l1 (plus back-edge cycle to root & helper-l1)
mkdir -p "${TMP_BRAIN_DIR}/swarm-w-h1/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/swarm-w-h1/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "helper-l2": {"conversation_id": "swarm-w-h2", "role": "worker", "added_by": "helper-l1"},
    "cycle-root": {"conversation_id": "swarm-coord-1", "role": "worker"},
    "cycle-self": {"conversation_id": "swarm-w-h1", "role": "worker"}
  }
}
EOF

# coord: 100k + 400k + 20k = 520,000
write_transcript "$CID_SWARM" <<'EOF'
{"type":"USER_INPUT","step_index":1,"created_at":"2026-12-12T00:00:00Z","input_tokens":999999}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:01Z","input_tokens":100000,"cache_read_tokens":400000,"output_tokens":20000}
EOF
# worker-alive: 200k + 800k + 50k = 1,050,000
write_transcript "swarm-w-alive" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:02Z","input_tokens":200000,"cache_read_tokens":800000,"output_tokens":50000}
EOF
# worker-killed: 50k + 250k + 10k = 310,000 (uses transcript_full.jsonl fallback)
write_transcript "swarm-w-killed" "transcript_full.jsonl" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:03Z","input_tokens":50000,"cache_read_tokens":250000,"output_tokens":10000}
EOF
# monitor: 10k + 40k + 2k = 52,000
write_transcript "swarm-w-mon" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:04Z","input_tokens":10000,"cache_read_tokens":40000,"output_tokens":2000}
EOF
# helper-l1: 80k + 100k + 20k = 200,000
write_transcript "swarm-w-h1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:05Z","input_tokens":80000,"cache_read_tokens":100000,"output_tokens":20000}
EOF
# helper-l2: 30k + 60k + 10k = 100,000
write_transcript "swarm-w-h2" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T00:00:06Z","input_tokens":30000,"cache_read_tokens":60000,"output_tokens":10000}
EOF

# Expected total = 520,000 + 1,050,000 + 310,000 + 52,000 + 200,000 + 100,000 = 2,232,000 -> 2.2M
SWARM_PAYLOAD='{"conversation_id":"swarm-coord-1","context_window":{"total_input_tokens":100000,"total_output_tokens":20000,"used_percentage":15.0},"terminal_width":140}'
assert_eq "$(run_helper "$SWARM_PAYLOAD")" "2232000" "swarm exact helper total"
out_swarm="$(run_script "$SWARM_PAYLOAD" | strip_ansi)"
assert_contains "$out_swarm" "tok 2.2M" "swarm formatted tok"

echo "[7/17] Non-swarm invoke_subagent + deduped union with members.json"
# Standalone invoke_subagent (no swarm/members.json)
CID_SUB="solo-coord-1"
mkdir -p "${TMP_BRAIN_DIR}/${CID_SUB}/.system_generated/subagents"
cat > "${TMP_BRAIN_DIR}/${CID_SUB}/.system_generated/subagents/sub-only-1.json" <<'EOF'
{"conversationId": "sub-only-1", "role": "research"}
EOF
write_transcript "$CID_SUB" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T00:01:00Z","input_tokens":10000,"cache_read_tokens":20000,"output_tokens":5000}
EOF
write_transcript "sub-only-1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T00:01:01Z","input_tokens":40000,"cache_read_tokens":120000,"output_tokens":5000}
EOF
# Expected = 35,000 + 165,000 = 200,000 -> 200k
SOLO_PAYLOAD='{"conversation_id":"solo-coord-1","context_window":{"total_input_tokens":10000,"total_output_tokens":5000},"terminal_width":140}'
assert_eq "$(run_helper "$SOLO_PAYLOAD")" "200000" "invoke_subagent exact total"
assert_contains "$(run_script "$SOLO_PAYLOAD" | strip_ansi)" "tok 200k" "invoke_subagent tok"

# Deduped union when ID overlaps in both members.json and subagents/*.json
CID_UNION="union-coord-1"
mkdir -p "${TMP_BRAIN_DIR}/${CID_UNION}/.system_generated/swarm" "${TMP_BRAIN_DIR}/${CID_UNION}/.system_generated/subagents"
cat > "${TMP_BRAIN_DIR}/${CID_UNION}/.system_generated/swarm/members.json" <<'EOF'
{"members":{"w-shared":{"conversation_id":"union-w-shared","role":"worker"}}}
EOF
cat > "${TMP_BRAIN_DIR}/${CID_UNION}/.system_generated/subagents/union-w-shared.json" <<'EOF'
{"conversationId":"union-w-shared"}
EOF
cat > "${TMP_BRAIN_DIR}/${CID_UNION}/.system_generated/subagents/union-sub-extra.json" <<'EOF'
{"conversationId":"union-sub-extra"}
EOF
write_transcript "$CID_UNION" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T00:02:00Z","input_tokens":1000,"output_tokens":500}
EOF
write_transcript "union-w-shared" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T00:02:01Z","input_tokens":20000,"output_tokens":1000}
EOF
write_transcript "union-sub-extra" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T00:02:02Z","input_tokens":30000,"output_tokens":2000}
EOF
# Expected = 1,500 + 21,000 + 32,000 = 54,500 (union-w-shared counted ONCE) -> 54.5k
UNION_PAYLOAD='{"conversation_id":"union-coord-1","context_window":{"total_input_tokens":1000,"total_output_tokens":500},"terminal_width":140}'
assert_eq "$(run_helper "$UNION_PAYLOAD")" "54500" "deduped union exact total"
assert_contains "$(run_script "$UNION_PAYLOAD" | strip_ansi)" "tok 54.5k" "deduped union tok"

echo "[8/17] Fork dedup (worker<-worker + worker<-coordinator + zero-token ERROR rows)"
CID_FORK="fork-coord-1"
mkdir -p "${TMP_BRAIN_DIR}/${CID_FORK}/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/${CID_FORK}/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "a-source": {"conversation_id": "fork-w-src", "role": "worker"},
    "b-forked-worker": {"conversation_id": "fork-w-child", "role": "worker"},
    "c-forked-coord": {"conversation_id": "fork-w-from-coord", "role": "worker"}
  }
}
EOF
# Coordinator: 2 PRs totaling 60,000 + 1 zero-token ERROR row
write_transcript "$CID_FORK" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T01:00:00Z","input_tokens":10000,"cache_read_tokens":15000,"output_tokens":5000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T01:00:05Z","input_tokens":5000,"cache_read_tokens":20000,"output_tokens":5000}
{"type":"PLANNER_RESPONSE","step_index":3,"status":"ERROR","created_at":"2026-12-12T01:00:06Z","input_tokens":0,"cache_read_tokens":0,"output_tokens":0}
EOF
# Worker forked from coordinator: copies both coordinator PRs (60,000) + adds unique 25,000
write_transcript "fork-w-from-coord" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T01:00:00Z","input_tokens":10000,"cache_read_tokens":15000,"output_tokens":5000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T01:00:05Z","input_tokens":5000,"cache_read_tokens":20000,"output_tokens":5000}
{"type":"PLANNER_RESPONSE","step_index":3,"status":"ERROR","created_at":"2026-12-12T01:00:06Z","input_tokens":0,"cache_read_tokens":0,"output_tokens":0}
{"type":"PLANNER_RESPONSE","step_index":4,"status":"DONE","created_at":"2026-12-12T01:00:10Z","input_tokens":5000,"cache_read_tokens":18000,"output_tokens":2000}
EOF
# Worker source: 1 PR = 100,000 + zero-token ERROR
write_transcript "fork-w-src" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T01:01:00Z","input_tokens":20000,"cache_read_tokens":70000,"output_tokens":10000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"ERROR","created_at":"2026-12-12T01:01:02Z","input_tokens":0,"cache_read_tokens":0,"output_tokens":0}
EOF
# Worker forked from fork-w-src: copies 100,000 + adds unique 40,000
write_transcript "fork-w-child" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T01:01:00Z","input_tokens":20000,"cache_read_tokens":70000,"output_tokens":10000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"ERROR","created_at":"2026-12-12T01:01:02Z","input_tokens":0,"cache_read_tokens":0,"output_tokens":0}
{"type":"PLANNER_RESPONSE","step_index":3,"status":"DONE","created_at":"2026-12-12T01:01:10Z","input_tokens":10000,"cache_read_tokens":25000,"output_tokens":5000}
EOF

# Expected deduped = coord 60,000 + w-from-coord unique 25,000 + w-src 100,000 + w-child unique 40,000 = 225,000 -> 225k
# (Naive sum would have been 385,000!)
FORK_PAYLOAD='{"conversation_id":"fork-coord-1","context_window":{"total_input_tokens":15000,"total_output_tokens":10000},"terminal_width":140}'
assert_eq "$(run_helper "$FORK_PAYLOAD")" "225000" "fork dedup exact total"
assert_contains "$(run_script "$FORK_PAYLOAD" | strip_ansi)" "tok 225k" "fork dedup tok"

# Also verify stdin_total > coord_disk_tokens still dedups fork:"coordinator" properly:
# coord_disk=60,000, stdin_total=80,000 -> max(60000, 80000) + unique_workers(165000) = 245,000
FORK_STDIN_HIGHER='{"conversation_id":"fork-coord-1","context_window":{"total_input_tokens":60000,"total_output_tokens":20000},"terminal_width":140}'
assert_eq "$(run_helper "$FORK_STDIN_HIGHER")" "245000" "stdin_total > coord_disk with fork dedup"

echo "[9/17] CHECKPOINT included, CANCELED excluded, ERROR included, all cache fields summed"
CID_ROWS="rows-coord-1"
write_transcript "$CID_ROWS" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T02:00:00Z","input_tokens":1000,"cache_read_tokens":2000,"cache_write_tokens":300,"cache_creation_input_tokens":400,"output_tokens":500}
{"type":"CHECKPOINT","step_index":2,"status":"DONE","created_at":"2026-12-12T02:00:05Z","input_tokens":10000,"cache_read_tokens":20000,"output_tokens":1000}
{"type":"PLANNER_RESPONSE","step_index":3,"status":"CANCELED","created_at":"2026-12-12T02:00:10Z","input_tokens":50000,"cache_read_tokens":50000,"output_tokens":5000}
{"type":"PLANNER_RESPONSE","step_index":4,"status":"ERROR","created_at":"2026-12-12T02:00:15Z","input_tokens":500,"cache_read_tokens":1500,"output_tokens":200}
EOF
# Expected = (1000+2000+300+400+500=4200) + (10000+20000+1000=31000) + (500+1500+200=2200) = 37,400 -> 37.4k
ROWS_PAYLOAD='{"conversation_id":"rows-coord-1","context_window":{"total_input_tokens":1000,"total_output_tokens":500},"terminal_width":140}'
assert_eq "$(run_helper "$ROWS_PAYLOAD")" "37400" "checkpoint/canceled/error exact total"
assert_contains "$(run_script "$ROWS_PAYLOAD" | strip_ansi)" "tok 37.4k" "checkpoint/canceled/error tok"

echo "[10/17] Incremental cache append, partial line, rewrite guard recovery, truncation, dynamic worker"
CID_CACHE="cache-coord-1"
mkdir -p "${TMP_BRAIN_DIR}/${CID_CACHE}/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/${CID_CACHE}/.system_generated/swarm/members.json" <<'EOF'
{"members":{"w1":{"conversation_id":"cache-w1","role":"worker"}}}
EOF
write_transcript "$CID_CACHE" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T03:00:00Z","input_tokens":10000,"output_tokens":2000}
EOF
write_transcript "cache-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T03:00:01Z","input_tokens":50000,"output_tokens":5000}
EOF
CACHE_PAYLOAD='{"conversation_id":"cache-coord-1","context_window":{"total_input_tokens":1000,"total_output_tokens":1000},"terminal_width":140}'
# Cold run: 12,000 + 55,000 = 67,000
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "67000" "cache cold run"
[ -f "${TMP_CACHE_DIR}/agy-statusline-tokens-${CID_CACHE}.json" ] || {
  printf 'FAIL [cache file]: expected cache file in %s\n' "$TMP_CACHE_DIR" >&2
  exit 1
}
# Warm fast path
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "67000" "cache warm fast path"

# Half-written trailing line (no newline): total stays 67,000
printf '%s' '{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T03:00:02Z","input_tokens":30000,' \
  >> "${TMP_BRAIN_DIR}/cache-w1/.system_generated/logs/transcript.jsonl"
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "67000" "cache partial trailing line"

# Finish the half-written line + newline: adds 33,000 -> 100,000
printf '%s\n' '"output_tokens":3000}' \
  >> "${TMP_BRAIN_DIR}/cache-w1/.system_generated/logs/transcript.jsonl"
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "100000" "cache completed partial append"

# Rewrite file LONGER in-place with altered prefix (triggers 256-byte tail guard mismatch!)
write_transcript "cache-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T03:00:01Z","input_tokens":1000,"output_tokens":1000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T03:00:02Z","input_tokens":2000,"output_tokens":1000}
{"type":"PLANNER_RESPONSE","step_index":3,"status":"DONE","created_at":"2026-12-12T03:00:03Z","input_tokens":3000,"output_tokens":1000,"note":"longer rewrite padding for guard recovery test"}
EOF
# Expected = coord 12,000 + rewritten w1 (2000+3000+4000=9000) = 21,000
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "21000" "cache rewrite-longer guard recovery"

# Truncate transcript shorter
write_transcript "cache-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T03:00:01Z","input_tokens":4000,"output_tokens":1000}
EOF
# Expected = 12,000 + 5,000 = 17,000
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "17000" "cache truncation recovery"

# Dynamically add a second worker to members.json
cat > "${TMP_BRAIN_DIR}/${CID_CACHE}/.system_generated/swarm/members.json" <<'EOF'
{"members":{"w1":{"conversation_id":"cache-w1","role":"worker"},"w2":{"conversation_id":"cache-w2","role":"worker"}}}
EOF
write_transcript "cache-w2" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T03:00:09Z","input_tokens":80000,"output_tokens":3000}
EOF
# Expected = 12,000 + 5,000 + 83,000 = 100,000 -> 100k
assert_eq "$(run_helper "$CACHE_PAYLOAD")" "100000" "cache dynamic new worker"
assert_contains "$(run_script "$CACHE_PAYLOAD" | strip_ansi)" "tok 100k" "cache dynamic worker tok"

echo "[11/17] Fallback without helper/python3 + TPS isolated from worker output tokens"
# Missing helper file: copy statusline.sh alone into temp dir
cp "$SCRIPT" "${TMP_STANDALONE_DIR}/statusline.sh"
chmod +x "${TMP_STANDALONE_DIR}/statusline.sh"
out_no_helper="$(printf '%s' "$SWARM_PAYLOAD" | AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" "${TMP_STANDALONE_DIR}/statusline.sh" | strip_ansi)"
assert_contains "$out_no_helper" "tok 120k" "missing helper falls back to stdin"

# Missing python3 on PATH
make_restricted_bin "${TMP_BIN_DIR}/no-py" "python3"
out_no_py="$(printf '%s' "$SWARM_PAYLOAD" | PATH="${TMP_BIN_DIR}/no-py" AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)"
assert_contains "$out_no_py" "tok 120k" "missing python3 falls back to stdin"

# Coordinator TPS strictly unaffected by worker output tokens accruing on disk
CID_TPS="swarm-tps-iso"
mkdir -p "${TMP_BRAIN_DIR}/${CID_TPS}/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/${CID_TPS}/.system_generated/swarm/members.json" <<'EOF'
{"members":{"w-heavy":{"conversation_id":"swarm-tps-w1","role":"worker"}}}
EOF
write_transcript "$CID_TPS" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T04:00:00Z","input_tokens":5000,"output_tokens":1000}
EOF
write_transcript "swarm-tps-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T04:00:01Z","input_tokens":100000,"output_tokens":100000}
EOF
run_script '{"conversation_id":"swarm-tps-iso","agent_state":"working","context_window":{"total_input_tokens":5000,"total_output_tokens":1000},"terminal_width":140}' 1000 >/dev/null
# Worker accrues +400,000 output tokens mid-turn while coordinator advances only +80
append_transcript "swarm-tps-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T04:00:02Z","input_tokens":100000,"output_tokens":400000}
EOF
run_script '{"conversation_id":"swarm-tps-iso","agent_state":"working","context_window":{"total_input_tokens":5000,"total_output_tokens":1080},"terminal_width":140}' 2000 >/dev/null
out_tps_iso="$(run_script '{"conversation_id":"swarm-tps-iso","agent_state":"idle","context_window":{"total_input_tokens":5000,"total_output_tokens":1170},"terminal_width":140}' 3000 | strip_ansi)"
# Total = max(6000, 6170) + 700,000 = 706,170 -> 706k; TPS stays 90.0 (coord delta 90 / 1.0s)
assert_contains "$out_tps_iso" "tok 706k" "tps-isolated combined tok"
assert_contains "$out_tps_iso" "SB off tps 90.0" "tps unaffected by worker output"

echo "[12/17] human_tokens() formatting (2097152->2.1M, B unit) + newline/non-numeric jq safety"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":2097152,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 2.1M" "2097152 -> 2.1M"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":999949999,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 999.9M" "999949999 -> 999.9M"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":999950000,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 1B" "999950000 -> 1B"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":1200000000,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 1.2B" "1.2B unit"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":12000000000,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 12B" "12B unit"
assert_contains "$(run_script '{"context_window":{"total_input_tokens":100400000000,"total_output_tokens":0},"terminal_width":140}' | strip_ansi)" "tok 100B" "100B unit"

# Newlines in cwd/branch/model + non-numeric total_input_tokens must NOT shift fields or zero valid fields
NL_PAYLOAD='{"cwd":"/tmp/dir\nline2","vcs":{"branch":"feat\nname","dirty":false},"model":{"display_name":"Gemini\n4"},"context_window":{"used_percentage":25.0,"total_input_tokens":"bad","total_output_tokens":50000},"terminal_width":140}'
out_nl="$(run_script "$NL_PAYLOAD" | strip_ansi)"
assert_contains "$out_nl" "25.0%" "newline/non-numeric preserves pct"
assert_contains "$out_nl" "tok 50k" "newline/non-numeric preserves valid token field"
assert_contains "$out_nl" "Gemini 4" "newline/non-numeric preserves model"

echo "[13/17] Missing jq graceful degradation"
make_restricted_bin "${TMP_BIN_DIR}/no-jq" "jq"
out_no_jq="$(printf '%s' "$SWARM_PAYLOAD" | PATH="${TMP_BIN_DIR}/no-jq" AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)"
assert_contains "$out_no_jq" "ctx " "missing jq renders ctx"
assert_contains "$out_no_jq" "tok 2.2M" "missing jq still uses python3 helper total"

echo "[14/17] Worker-side focus -> coordinator root resolution (multi-hop, orphan, cycle & coord immunity)"
CID_WF="wfocus-coord"
mkdir -p "${TMP_BRAIN_DIR}/${CID_WF}/.system_generated/swarm" \
         "${TMP_BRAIN_DIR}/${CID_WF}/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/wfocus-w1/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/wfocus-w2/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/wfocus-w3/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/wfocus-orphan/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/wfocus-other/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/${CID_WF}/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "coordinator": {"conversation_id": "wfocus-coord", "role": "coordinator"},
    "w1": {"conversation_id": "wfocus-w1", "role": "worker"},
    "w2": {"conversation_id": "wfocus-w2", "role": "worker"},
    "w3": {"conversation_id": "wfocus-w3", "role": "worker", "added_by": "w1"}
  }
}
EOF
# Misleading message inside coordinator itself must NOT redirect coordinator to wfocus-other
cat > "${TMP_BRAIN_DIR}/${CID_WF}/.system_generated/messages/misdirect.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"wfocus-other"}}
EOF
cat > "${TMP_BRAIN_DIR}/wfocus-other/.system_generated/swarm/members.json" <<'EOF'
{"members":{"other":{"conversation_id":"wfocus-other-w","role":"worker"}}}
EOF
# w1 points directly to wfocus-coord (camelCase); w3 points via multi-hop snake_case w3 -> w1 -> wfocus-coord
cat > "${TMP_BRAIN_DIR}/wfocus-w1/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"wfocus-coord"}}
EOF
cat > "${TMP_BRAIN_DIR}/wfocus-w2/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"wfocus-coord"}}
EOF
cat > "${TMP_BRAIN_DIR}/wfocus-w3/.system_generated/messages/m1.json" <<'EOF'
{"source_metadata":{"root_conversation_id":"wfocus-w1"}}
EOF
# Orphan worker points to wfocus-coord but is NOT listed in members.json (ensure_cid coverage)
cat > "${TMP_BRAIN_DIR}/wfocus-orphan/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"wfocus-coord"}}
EOF

write_transcript "$CID_WF" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:00Z","input_tokens":10000,"cache_read_tokens":40000,"output_tokens":2000}
EOF
write_transcript "wfocus-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:01Z","input_tokens":20000,"cache_read_tokens":80000,"output_tokens":3000}
EOF
write_transcript "wfocus-w2" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:02Z","input_tokens":30000,"cache_read_tokens":120000,"output_tokens":4000}
EOF
write_transcript "wfocus-w3" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:03Z","input_tokens":15000,"cache_read_tokens":35000,"output_tokens":1000}
EOF
write_transcript "wfocus-orphan" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:04Z","input_tokens":5000,"cache_read_tokens":15000,"output_tokens":1000}
EOF
write_transcript "wfocus-other" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:00:05Z","input_tokens":900000,"output_tokens":90000}
EOF

# Expected full swarm = 52,000 + 103,000 + 154,000 + 51,000 = 360,000 -> 360k
WF_COORD_PAYLOAD='{"conversation_id":"wfocus-coord","context_window":{"total_input_tokens":10000,"total_output_tokens":2000},"terminal_width":140}'
WF_W1_PAYLOAD='{"conversation_id":"wfocus-w1","context_window":{"total_input_tokens":20000,"total_output_tokens":3000},"terminal_width":140}'
WF_W3_PAYLOAD='{"conversation_id":"wfocus-w3","context_window":{"total_input_tokens":15000,"total_output_tokens":1000},"terminal_width":140}'
WF_ORPHAN_PAYLOAD='{"conversation_id":"wfocus-orphan","context_window":{"total_input_tokens":5000,"total_output_tokens":1000},"terminal_width":140}'
assert_eq "$(run_helper "$WF_COORD_PAYLOAD")" "360000" "coord not misdirected by own messages"
SHARED_CACHE_FILE="${TMP_CACHE_DIR}/agy-statusline-tokens-${CID_WF}.json"
SHARED_MTIME_BEFORE="$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$SHARED_CACHE_FILE")"
assert_eq "$(run_helper "$WF_W1_PAYLOAD")" "360000" "worker-side focus resolves full swarm"
SHARED_MTIME_AFTER="$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$SHARED_CACHE_FILE")"
assert_eq "$SHARED_MTIME_AFTER" "$SHARED_MTIME_BEFORE" "worker focus reuses shared coord cache without rewrite"
assert_eq "$(run_helper "$WF_W3_PAYLOAD")" "360000" "multi-hop worker->worker->coord resolves full swarm"
assert_contains "$(run_script "$WF_W1_PAYLOAD" | strip_ansi)" "tok 360k" "worker-side statusline renders full swarm tok"
# Orphan focused worker includes itself via ensure_cid: 360,000 + 21,000 = 381,000
assert_eq "$(run_helper "$WF_ORPHAN_PAYLOAD")" "381000" "orphan focused worker included via ensure_cid"

# Pure message cycle (mcyc-a <-> mcyc-b, neither owns members.json or subagents/) -> falls back to focused_cid cleanly
mkdir -p "${TMP_BRAIN_DIR}/mcyc-a/.system_generated/messages" "${TMP_BRAIN_DIR}/mcyc-b/.system_generated/messages"
cat > "${TMP_BRAIN_DIR}/mcyc-a/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"mcyc-b"}}
EOF
cat > "${TMP_BRAIN_DIR}/mcyc-b/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"mcyc-a"}}
EOF
write_transcript "mcyc-a" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:01:00Z","input_tokens":7000,"output_tokens":1000}
EOF
write_transcript "mcyc-b" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T05:01:01Z","input_tokens":9000,"output_tokens":1000}
EOF
assert_eq "$(run_helper '{"conversation_id":"mcyc-a","context_window":{"total_input_tokens":7000,"total_output_tokens":1000}}')" "8000" "pure message cycle falls back to focused_cid"

echo "[15/17] Focused in-flight output delta (coordinator, forked worker, and prior CANCELED unsuppressed)"
CID_IF="inflight-coord"
mkdir -p "${TMP_BRAIN_DIR}/${CID_IF}/.system_generated/swarm" \
         "${TMP_BRAIN_DIR}/inflight-w1/.system_generated/messages" \
         "${TMP_BRAIN_DIR}/inflight-fork/.system_generated/messages"
cat > "${TMP_BRAIN_DIR}/${CID_IF}/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "coordinator": {"conversation_id": "inflight-coord", "role": "coordinator"},
    "w1": {"conversation_id": "inflight-w1", "role": "worker"},
    "w-fork": {"conversation_id": "inflight-fork", "role": "worker"}
  }
}
EOF
cat > "${TMP_BRAIN_DIR}/inflight-w1/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"inflight-coord"}}
EOF
cat > "${TMP_BRAIN_DIR}/inflight-fork/.system_generated/messages/m1.json" <<'EOF'
{"sourceMetadata":{"rootConversationId":"inflight-coord"}}
EOF

# Coordinator: DONE (10k + 90k + 2k = 102k) + CANCELED (5k + 45k + 1.5k = excluded!)
write_transcript "$CID_IF" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T06:00:00Z","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":2000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"CANCELED","created_at":"2026-12-12T06:00:05Z","input_tokens":5000,"cache_read_tokens":45000,"output_tokens":1500}
EOF
# Worker 1: 50k + 150k + 5k = 205k
write_transcript "inflight-w1" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T06:00:10Z","input_tokens":50000,"cache_read_tokens":150000,"output_tokens":5000}
EOF
# Forked worker: copied coord step 1 (102k, out=2k) + unique step 2 (20k + 30k + 3k = 53k); raw_out = 5k
write_transcript "inflight-fork" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T06:00:00Z","input_tokens":10000,"cache_read_tokens":90000,"output_tokens":2000}
{"type":"PLANNER_RESPONSE","step_index":2,"status":"DONE","created_at":"2026-12-12T06:00:15Z","input_tokens":20000,"cache_read_tokens":30000,"output_tokens":3000}
EOF

# Deduped full disk = 102,000 + 205,000 + 53,000 = 360,000 (nocache = 12,000 + 55,000 + 23,000 = 90,000)
# 1) Coordinator streaming +5,000 output (stdin_out = 7,000 vs non-canceled raw_out = 2,000):
#    Must reflect +5,000 -> 365,000 (NOT masked by 90k cache, NOT suppressed by 1,500 CANCELED out!)
IF_COORD_STREAM='{"conversation_id":"inflight-coord","context_window":{"total_input_tokens":10000,"total_output_tokens":7000},"terminal_width":140}'
assert_eq "$(run_helper "$IF_COORD_STREAM")" "365000" "coord in-flight +5k unsuppressed by cache or CANCELED"
assert_contains "$(run_script "$IF_COORD_STREAM" | strip_ansi)" "tok 365k" "coord in-flight statusline tok"

# 2) Forked worker idle (stdin_out = 5,000 == raw_out 5,000) -> exact 360,000 (0 pre-fork double-count)
IF_FORK_IDLE='{"conversation_id":"inflight-fork","context_window":{"total_input_tokens":30000,"total_output_tokens":5000},"terminal_width":140}'
assert_eq "$(run_helper "$IF_FORK_IDLE")" "360000" "forked worker idle exact deduped total"
# 3) Forked worker streaming +4,000 (stdin_out = 9,000 vs raw_out = 5,000) -> 364,000
IF_FORK_STREAM='{"conversation_id":"inflight-fork","context_window":{"total_input_tokens":30000,"total_output_tokens":9000},"terminal_width":140}'
assert_eq "$(run_helper "$IF_FORK_STREAM")" "364000" "forked worker in-flight +4k without pre-fork double-count"
assert_contains "$(run_script "$IF_FORK_STREAM" | strip_ansi)" "tok 364k" "forked worker in-flight statusline tok"

echo "[16/17] stdin.transcript_path brain-dir & fallback cid derivation + STATUSLINE_AGY_BRAIN_DIR alias"
CID_TP="tp-coord-1"
mkdir -p "${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/swarm" \
         "${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/logs" \
         "${TMP_TP_BRAIN_DIR}/tp-w1/.system_generated/logs"
cat > "${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/swarm/members.json" <<'EOF'
{"members":{"coordinator":{"conversation_id":"tp-coord-1","role":"coordinator"},"w1":{"conversation_id":"tp-w1","role":"worker"}}}
EOF
cat > "${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/logs/transcript.jsonl" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T07:00:00Z","input_tokens":40000,"cache_read_tokens":100000,"output_tokens":10000}
EOF
cat > "${TMP_TP_BRAIN_DIR}/tp-w1/.system_generated/logs/transcript.jsonl" <<'EOF'
{"type":"PLANNER_RESPONSE","step_index":1,"status":"DONE","created_at":"2026-12-12T07:00:01Z","input_tokens":50000,"cache_read_tokens":200000,"output_tokens":20000}
EOF

# Expected = 150,000 + 270,000 = 420,000 -> 420k
# Omit conversation_id & session_id AND unset AGY_BRAIN_DIR / STATUSLINE_AGY_BRAIN_DIR / AGY_DATA_DIR
TP_ONLY_PAYLOAD="{\"transcript_path\":\"${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/logs/transcript.jsonl\",\"agent_state\":\"working\",\"context_window\":{\"total_input_tokens\":40000,\"total_output_tokens\":10000},\"terminal_width\":140}"
assert_eq "$(printf '%s' "$TP_ONLY_PAYLOAD" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" python3 "$HELPER")" "420000" "transcript_path derives brain_dir and cid"
out_tp_only="$(printf '%s' "$TP_ONLY_PAYLOAD" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" STATUSLINE_NOW_MS=10000 HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tp_only" "tok 420k" "statusline derives total from transcript_path without conversation_id"
# Verify TPS also works via transcript_path-derived CONV_ID
printf '%s' "{\"transcript_path\":\"${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/logs/transcript.jsonl\",\"agent_state\":\"working\",\"context_window\":{\"total_input_tokens\":40000,\"total_output_tokens\":10080},\"terminal_width\":140}" \
  | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" STATUSLINE_NOW_MS=11000 HOME="$TMP_HOME_DIR" "$SCRIPT" >/dev/null
out_tp_tps="$(printf '%s' "{\"transcript_path\":\"${TMP_TP_BRAIN_DIR}/${CID_TP}/.system_generated/logs/transcript.jsonl\",\"agent_state\":\"idle\",\"context_window\":{\"total_input_tokens\":40000,\"total_output_tokens\":10170},\"terminal_width\":140}" \
  | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" STATUSLINE_NOW_MS=12000 HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tp_tps" "SB off tps 90.0" "TPS works via transcript_path-derived CONV_ID"

# STATUSLINE_AGY_BRAIN_DIR alias (no transcript_path, no AGY_BRAIN_DIR)
ALIAS_PAYLOAD='{"conversation_id":"tp-coord-1","context_window":{"total_input_tokens":40000,"total_output_tokens":10000},"terminal_width":140}'
assert_eq "$(printf '%s' "$ALIAS_PAYLOAD" | STATUSLINE_AGY_BRAIN_DIR="$TMP_TP_BRAIN_DIR" STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" python3 "$HELPER")" "420000" "STATUSLINE_AGY_BRAIN_DIR alias works"
assert_contains "$(printf '%s' "$ALIAS_PAYLOAD" | STATUSLINE_AGY_BRAIN_DIR="$TMP_TP_BRAIN_DIR" STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)" "tok 420k" "STATUSLINE_AGY_BRAIN_DIR statusline tok"

echo "[17/17] STATUSLINE_TOKEN_MODE=nocache toggle preserves shared full cache"
IF_COORD_IDLE='{"conversation_id":"inflight-coord","context_window":{"total_input_tokens":10000,"total_output_tokens":2000},"terminal_width":140}'
# Prime default (full) cache -> 360,000
assert_eq "$(run_helper "$IF_COORD_IDLE")" "360000" "full mode prime"
IF_CACHE_FILE="${TMP_CACHE_DIR}/agy-statusline-tokens-${CID_IF}.json"
IF_MTIME_BEFORE="$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$IF_CACHE_FILE")"
# Toggle nocache (lowercase & uppercase) -> 90,000 without rewriting shared cache
assert_eq "$(STATUSLINE_TOKEN_MODE=nocache run_helper "$IF_COORD_IDLE")" "90000" "nocache mode exact in+out"
assert_eq "$(STATUSLINE_TOKEN_MODE=NOCACHE run_helper "$IF_COORD_IDLE")" "90000" "NOCACHE case-insensitive"
assert_contains "$(STATUSLINE_TOKEN_MODE=nocache run_script "$IF_COORD_IDLE" | strip_ansi)" "tok 90k" "nocache statusline tok"
# Nocache + in-flight streaming (+5,000) -> 95,000
assert_eq "$(STATUSLINE_TOKEN_MODE=nocache run_helper "$IF_COORD_STREAM")" "95000" "nocache + in-flight +5k"
IF_MTIME_AFTER="$(python3 -c 'import os,sys; print(os.stat(sys.argv[1]).st_mtime_ns)' "$IF_CACHE_FILE")"
assert_eq "$IF_MTIME_AFTER" "$IF_MTIME_BEFORE" "nocache toggle did not rewrite shared cache"
# Default full mode still returns exact 360,000
assert_eq "$(run_helper "$IF_COORD_IDLE")" "360000" "full mode unaffected after nocache toggle"
assert_contains "$(run_script "$IF_COORD_IDLE" | strip_ansi)" "tok 360k" "full mode statusline tok after nocache toggle"

echo "PASS: all agy statusline checks succeeded."
