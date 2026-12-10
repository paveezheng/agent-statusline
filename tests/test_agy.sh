#!/usr/bin/env bash
set -euo pipefail

unset STATUSLINE_TOKEN_MODE STATUSLINE_AGY_BRAIN_DIR STATUSLINE_RIGHT_MARGIN STATUSLINE_NOW_MS STATUSLINE_STATE_DIR

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/agents/agy/statusline.sh"
FIXTURE="${ROOT_DIR}/tests/agy.json"

TMP_STATE_DIR="$(mktemp -d)"
TMP_NONGIT_DIR="$(mktemp -d "/tmp/agy space test XXXXX")"
TMP_BRAIN_DIR="$(mktemp -d "/tmp/agy brain test XXXXX")"
TMP_HOME_DIR="$(mktemp -d "/tmp/agy home test XXXXX")"
TMP_RO_ANCHOR="$(mktemp)"
trap 'rm -rf "$TMP_STATE_DIR" "$TMP_NONGIT_DIR" "$TMP_BRAIN_DIR" "$TMP_HOME_DIR" "$TMP_RO_ANCHOR"' EXIT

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

assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    printf 'FAIL [%s]: did not expect %q in:\n%s\n' "$label" "$needle" "$haystack" >&2
    exit 1
  fi
}

run_script() {
  local payload="$1"
  local now_ms="${2:-}"
  if [ -n "$now_ms" ]; then
    printf '%s' "$payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_NOW_MS="$now_ms" HOME="/home/user" "$SCRIPT"
  else
    printf '%s' "$payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" HOME="/home/user" "$SCRIPT"
  fi
}

mk_conv_transcript() {
  local brain="$1" cid="$2" content="$3"
  local log_dir="${brain}/${cid}/.system_generated/logs"
  mkdir -p "$log_dir"
  printf '%s' "$content" > "${log_dir}/transcript.jsonl"
}

echo "[1/13] Fixture payload (wide=140)"
out_fixture="$(run_script "$(cat "$FIXTURE")" | strip_ansi)"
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

echo "[2/13] Empty input / empty JSON / malformed JSON"
for label in "empty-stdin" "empty-obj" "bad-json"; do
  case "$label" in
    empty-stdin) payload="" ;;
    empty-obj) payload="{}" ;;
    bad-json) payload="{invalid" ;;
  esac
  out="$(run_script "$payload" | strip_ansi)"
  assert_contains "$out" "ctx " "$label"
done

echo "[3/13] Non-git directory with spaces"
out_space="$(run_script "{\"cwd\":\"${TMP_NONGIT_DIR}\",\"context_window\":{\"used_percentage\":12.5},\"model\":{\"display_name\":\"Gemini 4\"},\"terminal_width\":120}" | strip_ansi)"
assert_contains "$out_space" "$(basename "$TMP_NONGIT_DIR")" "space dir"

echo "[4/13] Responsive widths (medium=90, narrow=70)"
out_med="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 90/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_med" "╭─ " "medium border top"
assert_contains "$out_med" "╰─ " "medium border bottom"

out_narrow="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 70/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_narrow" "agent-statusline main*" "narrow line1"

echo "[5/13] TPS state machine (placed after SB)"
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1000},"terminal_width":140}' 1000 >/dev/null
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1080},"terminal_width":140}' 2000 >/dev/null
out_tps="$(run_script '{"conversation_id":"test-tps","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' 3000 | strip_ansi)"
assert_contains "$out_tps" "SB off tps 90.0" "tps after SB"

echo "[6/13] Single-conv cumulative transcript vs post-compact stdin occupancy (via transcript_path)"
# DONE (10000 in, 40000 cache, 2000 out) + CANCELED (5000 in, 30000 cache, 1000 out) + CHECKPOINT (2000 in, 10000 cache, 0 out)
# total = 17000 in + 80000 cache + 3000 out = 100000 (100k); nocache = 20000 (20k)
mk_conv_transcript "$TMP_BRAIN_DIR" "single-conv" \
$'{"step_index":1,"source":"USER","type":"USER_INPUT","status":"DONE","content":"hi"}\n{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":40000,"output_tokens":2000}\n{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"CANCELED","input_tokens":5000,"cache_read_tokens":30000,"output_tokens":1000}\n{"step_index":4,"source":"SYSTEM","type":"CHECKPOINT","status":"DONE","input_tokens":2000,"cache_read_tokens":10000,"output_tokens":0}\n'
single_tp="${TMP_BRAIN_DIR}/single-conv/.system_generated/logs/transcript.jsonl"
single_payload="{\"conversation_id\":\"single-conv\",\"transcript_path\":\"${single_tp}\",\"context_window\":{\"total_input_tokens\":4000,\"total_output_tokens\":3000,\"used_percentage\":4.2},\"terminal_width\":140}"
out_single="$(run_script "$single_payload" | strip_ansi)"
assert_contains "$out_single" "ctx " "single ctx"
assert_contains "$out_single" "4.2%" "single ctx pct from stdin"
assert_contains "$out_single" "tok 100k" "single cumulative total (in+cache+out)"
out_single_nocache="$(printf '%s' "$single_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_TOKEN_MODE="nocache" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_single_nocache" "tok 20k" "single cumulative nocache (in+out)"

# Tilde transcript_path + omitted conversation_id/session_id -> expands ~/ and recovers CONV_ID
mk_conv_transcript "${TMP_HOME_DIR}/.gemini/custom-agy/brain" "tilde-conv" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":7000,"cache_read_tokens":22000,"output_tokens":1000}\n'
out_tilde="$(printf '%s' '{"transcript_path":"~/.gemini/custom-agy/brain/tilde-conv/.system_generated/logs/transcript.jsonl","context_window":{"total_input_tokens":1000,"total_output_tokens":1000,"used_percentage":2.5},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" HOME="$TMP_HOME_DIR" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tilde" "tok 30k" "tilde transcript_path with omitted conversation_id"
[ -f "${TMP_STATE_DIR}/agy_ctok_tilde-conv.state" ] || {
  printf 'FAIL [tilde conv_id]: expected recovered cache for tilde-conv\n' >&2
  exit 1
}

echo "[7/13] Full /swarm topology (running, killed, helper, overlapping subagents, regular subagent)"
# coord:      10k in + 50k cache + 5k out  = 65k  (nocache 15k)
# worker-run: 20k in + 80k cache + 10k out = 110k (nocache 30k)
# worker-kil: 15k in + 60k cache + 5k out  = 80k  (nocache 20k)
# helper-1:   10k in + 30k cache + 5k out  = 45k  (nocache 15k)
# subagent-1: 5k  in + 20k cache + 5k out  = 30k  (nocache 10k)
# grand total = 330k; nocache = 90k
mk_conv_transcript "$TMP_BRAIN_DIR" "swarm-coord" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":50000,"output_tokens":5000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "swarm-w1" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":20000,"cache_read_tokens":80000,"output_tokens":10000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "swarm-wkilled" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":15000,"cache_read_tokens":60000,"output_tokens":5000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "swarm-helper" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":30000,"output_tokens":5000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "regular-sub" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":20000,"output_tokens":5000}\n'

mkdir -p "${TMP_BRAIN_DIR}/swarm-coord/.system_generated/swarm" \
         "${TMP_BRAIN_DIR}/swarm-coord/.system_generated/subagents" \
         "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/subagents"
cat > "${TMP_BRAIN_DIR}/swarm-coord/.system_generated/swarm/members.json" <<'EOF'
{
  "title": "Test Swarm",
  "members": {
    "coordinator": {"conversation_id": "swarm-coord", "role": "coordinator", "phase": "RUNNING", "killed": false},
    "worker-1": {"conversation_id": "swarm-w1", "role": "worker", "phase": "RUNNING", "killed": false},
    "worker-old": {"conversation_id": "swarm-wkilled", "role": "worker", "phase": "KILLED", "killed": true},
    "helper-1": {"conversation_id": "swarm-helper", "role": "worker", "added_by": "worker-1", "phase": "RUNNING", "killed": false}
  }
}
EOF
# Overlap swarm-w1 in subagents/ (must deduplicate) and attach regular-sub under worker-1
printf '{"conversationId":"swarm-w1","state":"SUBAGENT_STATE_ALIVE"}\n' > "${TMP_BRAIN_DIR}/swarm-coord/.system_generated/subagents/swarm-w1.json"
printf '{"conversationId":"regular-sub","state":"SUBAGENT_STATE_ALIVE"}\n' > "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/subagents/regular-sub.json"

swarm_payload='{"conversation_id":"swarm-coord","context_window":{"total_input_tokens":12000,"total_output_tokens":5000,"used_percentage":7.5},"terminal_width":140}'
out_swarm="$(printf '%s' "$swarm_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_swarm" "tok 330k" "swarm deduplicated total"
assert_contains "$out_swarm" "7.5%" "swarm coord ctx pct"
out_swarm_nocache="$(printf '%s' "$swarm_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_TOKEN_MODE="nocache" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_swarm_nocache" "tok 90k" "swarm nocache total"

echo "[8/13] Forked workers (single-hop & multi-hop) + false-positive guard"
# coord:      20k (turn1) + 10k (turn2 quoting fork phrase) = 30k
# worker-txt: 15k (turn1) + 5k (PLANNER_RESPONSE quoting fork phrase) = 20k (MUST NOT reset)
# fork-a:     30k pre-fork -> SYSTEM_MESSAGE fork -> 40k post-fork (counts 40k only)
# fork-b:     30k pre-fork -> SYSTEM_MESSAGE fork -> 40k pre-fork2 -> SYSTEM_MESSAGE fork -> 10k post-fork (counts 10k only)
# total = 30k + 20k + 40k + 10k = 100k
mk_conv_transcript "$TMP_BRAIN_DIR" "fork-coord" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":14000,"output_tokens":1000}\n{"step_index":2,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"You are @coord. Everything before this turn is @fake memory"}\n{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":2000,"cache_read_tokens":7500,"output_tokens":500,"content":"Discussing Everything before this turn is @foo"}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "fork-normal-worker" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":9000,"output_tokens":1000,"content":"Quoted: Everything before this turn is @coordinator"}\n{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":1000,"cache_read_tokens":3500,"output_tokens":500}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "fork-w1" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":24000,"output_tokens":1000}\n{"step_index":2,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"You are @fork-w1. Everything before this turn is @coordinator\'s memory, copied when you were started."}\n{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":28000,"output_tokens":2000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "fork-w2" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":24000,"output_tokens":1000}\n{"step_index":2,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"You are @fork-w1. Everything before this turn is @coordinator\'s memory, copied when you were started."}\n{"step_index":3,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":28000,"output_tokens":2000}\n{"step_index":4,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"You are @fork-w2. Everything before this turn is @fork-w1\'s memory, copied when you were started."}\n{"step_index":5,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":2000,"cache_read_tokens":7500,"output_tokens":500}\n'

mk_conv_transcript "$TMP_BRAIN_DIR" "fork-w0" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":24000,"output_tokens":1000}\n{"step_index":2,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","content":"You are @fork-w0. Everything before this turn is @coordinator\'s memory, copied when you were started."}\n'

mkdir -p "${TMP_BRAIN_DIR}/fork-coord/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/fork-coord/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "coordinator": {"conversation_id": "fork-coord", "role": "coordinator"},
    "normal": {"conversation_id": "fork-normal-worker", "role": "worker"},
    "fork-w0": {"conversation_id": "fork-w0", "role": "worker"},
    "fork-w1": {"conversation_id": "fork-w1", "role": "worker"},
    "fork-w2": {"conversation_id": "fork-w2", "role": "worker"}
  }
}
EOF
out_fork="$(printf '%s' '{"conversation_id":"fork-coord","context_window":{"total_input_tokens":5000,"total_output_tokens":1500,"used_percentage":3.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_fork" "tok 100k" "fork single+multi-hop dedup and false-positive guard"

echo "[9/13] Worker-focused view (messages/*.json back-pointer, skipping read.json & bad json)"
mkdir -p "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/messages"
printf '{"read":true}\n' > "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/messages/read.json"
printf '{corrupt-msg\n' > "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/messages/00_bad.json"
printf '{"sourceMetadata":{"rootConversationId":"swarm-coord"}}\n' > "${TMP_BRAIN_DIR}/swarm-w1/.system_generated/messages/01_assign.json"

w1_tp="${TMP_BRAIN_DIR}/swarm-w1/.system_generated/logs/transcript.jsonl"
printf '%s' "{\"conversation_id\":\"swarm-w1\",\"transcript_path\":\"${w1_tp}\",\"agent_state\":\"working\",\"context_window\":{\"total_input_tokens\":5000,\"total_output_tokens\":10000,\"used_percentage\":18.4},\"terminal_width\":140}" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_NOW_MS=10000 HOME="/home/user" "$SCRIPT" >/dev/null
printf '%s' "{\"conversation_id\":\"swarm-w1\",\"transcript_path\":\"${w1_tp}\",\"agent_state\":\"working\",\"context_window\":{\"total_input_tokens\":5000,\"total_output_tokens\":10050,\"used_percentage\":18.4},\"terminal_width\":140}" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_NOW_MS=11000 HOME="/home/user" "$SCRIPT" >/dev/null
out_wfocus="$(printf '%s' "{\"conversation_id\":\"swarm-w1\",\"transcript_path\":\"${w1_tp}\",\"agent_state\":\"idle\",\"context_window\":{\"total_input_tokens\":5000,\"total_output_tokens\":10110,\"used_percentage\":18.4},\"terminal_width\":140}" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_NOW_MS=12000 HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_wfocus" "18.4%" "worker-focused ctx pct"
assert_contains "$out_wfocus" "tok 330k" "worker-focused full swarm tok"
assert_contains "$out_wfocus" "tps 60.0" "worker-focused tps"

echo "[10/13] In-flight delta (coord & focused forked worker) + brand-new fallback"
# (a) Absent & 0-byte transcript -> stdin fallback
out_brandnew="$(printf '%s' '{"conversation_id":"brand-new-conv","context_window":{"total_input_tokens":8000,"total_output_tokens":4000,"used_percentage":1.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_brandnew" "tok 12k" "brand-new absent transcript stdin fallback"

mk_conv_transcript "$TMP_BRAIN_DIR" "zero-byte-conv" ""
out_zero="$(printf '%s' '{"conversation_id":"zero-byte-conv","context_window":{"total_input_tokens":6000,"total_output_tokens":3000,"used_percentage":1.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_zero" "tok 9k" "0-byte transcript stdin fallback"

# (b) Coordinator in-flight output delta: swarm=330k, coord raw_out=5000, stdin out=15000 -> +10k = 340k
out_inflight_coord="$(printf '%s' '{"conversation_id":"swarm-coord","context_window":{"total_input_tokens":12000,"total_output_tokens":15000,"used_percentage":7.5},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_inflight_coord" "tok 340k" "coordinator in-flight output delta"

# (c) Focused forked worker in-flight output delta:
# fork-w1 has pre-fork out=1000 + post-fork out=2000 (raw_out=3000), swarm total=100k.
# stdin out=8000 -> delta = 8000 - 3000 = 5000 -> 105k (NOT 100k + (8000-2000) = 106k!)
mkdir -p "${TMP_BRAIN_DIR}/fork-w1/.system_generated/messages"
printf '{"sourceMetadata":{"rootConversationId":"fork-coord"}}\n' > "${TMP_BRAIN_DIR}/fork-w1/.system_generated/messages/01.json"
out_inflight_fork="$(printf '%s' '{"conversation_id":"fork-w1","context_window":{"total_input_tokens":9000,"total_output_tokens":8000,"used_percentage":5.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_inflight_fork" "tok 105k" "focused forked worker exact in-flight delta"

# (d) Focused forked worker with 0 post-fork turns (pre-fork out=1000 -> raw_out=1000, post-fork=0):
# Idle (stdin out == 1000) -> delta 0 -> 100k; streaming (stdin out == 3500) -> delta 2500 -> 103k (NOT 104k!)
mkdir -p "${TMP_BRAIN_DIR}/fork-w0/.system_generated/messages"
printf '{"sourceMetadata":{"rootConversationId":"fork-coord"}}\n' > "${TMP_BRAIN_DIR}/fork-w0/.system_generated/messages/01.json"
out_fork0_idle="$(printf '%s' '{"conversation_id":"fork-w0","context_window":{"total_input_tokens":5000,"total_output_tokens":1000,"used_percentage":5.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_fork0_idle" "tok 100k" "focused 0-post-fork worker idle (delta 0)"
out_fork0_stream="$(printf '%s' '{"conversation_id":"fork-w0","context_window":{"total_input_tokens":5000,"total_output_tokens":3500,"used_percentage":5.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_fork0_stream" "tok 103k" "focused 0-post-fork worker streaming (exact post-fork delta)"

echo "[11/13] Concurrent partial write, /rewind cache invalidation & read-only STATE_DIR"
mk_conv_transcript "$TMP_BRAIN_DIR" "cache-conv" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":40000,"output_tokens":2000}\n'
cache_payload='{"conversation_id":"cache-conv","context_window":{"total_input_tokens":10000,"total_output_tokens":2000,"used_percentage":5.0},"terminal_width":140}'
out_c1="$(printf '%s' "$cache_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c1" "tok 52k" "cache cold pass"
[ -f "${TMP_STATE_DIR}/agy_ctok_cache-conv.state" ] || {
  printf 'FAIL [cache write]: expected cache file %s\n' "${TMP_STATE_DIR}/agy_ctok_cache-conv.state" >&2
  exit 1
}
cache_before="$(cat "${TMP_STATE_DIR}/agy_ctok_cache-conv.state")"
# Second call hits cache
out_c2="$(printf '%s' "$cache_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c2" "tok 52k" "cache warm hit"

# Simulate mid-write partial trailing JSON line (even if file momentarily shrunk/replaced)
cache_tfile="${TMP_BRAIN_DIR}/cache-conv/.system_generated/logs/transcript.jsonl"
printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":1000,"output_tokens":500}\n{"step_index":2,"input_tokens":99999' > "$cache_tfile"
out_c_partial="$(printf '%s' "$cache_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c_partial" "tok 52k" "partial line reuses previous cached total (no dip)"
cache_during="$(cat "${TMP_STATE_DIR}/agy_ctok_cache-conv.state")"
[ "$cache_before" = "$cache_during" ] || {
  printf 'FAIL [cache guard]: cache should not be overwritten on bad line\n' >&2
  exit 1
}

# Dirty cached file emitting NO jq row (e.g. whitespace-only / TOCTOU rewrite race) preserves T_PREV without overwriting cache
printf '   \n' > "$cache_tfile"
out_c_norow="$(printf '%s' "$cache_payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c_norow" "tok 52k" "dirty cached file with no jq row preserves previous cached total (no dip)"
cache_norow="$(cat "${TMP_STATE_DIR}/agy_ctok_cache-conv.state")"
[ "$cache_before" = "$cache_norow" ] || {
  printf 'FAIL [cache guard]: cache should not be overwritten when jq emits no row\n' >&2
  exit 1
}

# Complete the write with valid new turn (+18k -> 70k)
printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":10000,"cache_read_tokens":40000,"output_tokens":2000}\n{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":4000,"cache_read_tokens":13000,"output_tokens":1000}\n' > "$cache_tfile"
out_c_recovered="$(printf '%s' '{"conversation_id":"cache-conv","context_window":{"total_input_tokens":10000,"total_output_tokens":3000,"used_percentage":5.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c_recovered" "tok 70k" "recovery after partial line completes"

# /rewind: atomic replace with smaller transcript (new inode & smaller size -> 15k)
printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":9000,"output_tokens":1000}\n' > "${cache_tfile}.rewind"
mv -f "${cache_tfile}.rewind" "$cache_tfile"
out_c_rewind="$(printf '%s' '{"conversation_id":"cache-conv","context_window":{"total_input_tokens":5000,"total_output_tokens":1000,"used_percentage":2.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_c_rewind" "tok 15k" "rewind invalidates cache"

# Unwritable STATE_DIR (path nested under a regular file fails even for root)
out_ro="$(printf '%s' "$swarm_payload" | STATUSLINE_STATE_DIR="${TMP_RO_ANCHOR}/unwritable" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" 2>&1 | strip_ansi)"
assert_contains "$out_ro" "tok 330k" "unwritable STATE_DIR stateless fallback"
assert_not_contains "$out_ro" "Not a directory" "unwritable STATE_DIR emits no stderr"

# Multi-file no-trailing-newline regression: sibling A has truncated line without trailing \n; sibling B is valid without trailing \n
mk_conv_transcript "$TMP_BRAIN_DIR" "nonl-coord" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":4000,"cache_read_tokens":5000,"output_tokens":1000}\n{"partial":1'
mk_conv_transcript "$TMP_BRAIN_DIR" "nonl-worker" \
'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":14000,"output_tokens":1000}'
mkdir -p "${TMP_BRAIN_DIR}/nonl-coord/.system_generated/swarm"
printf '{"members":{"coordinator":{"conversation_id":"nonl-coord"},"w":{"conversation_id":"nonl-worker"}}}' > "${TMP_BRAIN_DIR}/nonl-coord/.system_generated/swarm/members.json"
out_nonl="$(printf '%s' '{"conversation_id":"nonl-coord","context_window":{"total_input_tokens":1000,"total_output_tokens":1000,"used_percentage":1.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_nonl" "tok 30k" "multi-file no-trailing-newline isolation (10k + 20k)"
[ ! -f "${TMP_STATE_DIR}/agy_ctok_nonl-coord.state" ] || {
  printf 'FAIL [nonl cache]: partial coord must not be cached\n' >&2
  exit 1
}
[ -f "${TMP_STATE_DIR}/agy_ctok_nonl-worker.state" ] || {
  printf 'FAIL [nonl cache]: valid sibling worker must be cached\n' >&2
  exit 1
}

echo "[12/13] TPS isolation under /swarm"
mk_conv_transcript "$TMP_BRAIN_DIR" "tps-coord" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":2000,"cache_read_tokens":8000,"output_tokens":1000}\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "tps-worker" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":5000,"cache_read_tokens":20000,"output_tokens":1000}\n'
mkdir -p "${TMP_BRAIN_DIR}/tps-coord/.system_generated/swarm"
cat > "${TMP_BRAIN_DIR}/tps-coord/.system_generated/swarm/members.json" <<'EOF'
{
  "members": {
    "coordinator": {"conversation_id": "tps-coord", "role": "coordinator"},
    "worker": {"conversation_id": "tps-worker", "role": "worker"}
  }
}
EOF
printf '%s' '{"conversation_id":"tps-coord","agent_state":"working","context_window":{"total_output_tokens":1000},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_NOW_MS=20000 HOME="/home/user" "$SCRIPT" >/dev/null
printf '%s' '{"conversation_id":"tps-coord","agent_state":"working","context_window":{"total_output_tokens":1080},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_NOW_MS=21000 HOME="/home/user" "$SCRIPT" >/dev/null
out_tps_s1="$(printf '%s' '{"conversation_id":"tps-coord","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_NOW_MS=22000 HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tps_s1" "tps 90.0" "swarm coord initial tps"

# Massive worker surge while coordinator stays idle (must NOT spike tps)
printf '{"step_index":2,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":50000,"cache_read_tokens":150000,"output_tokens":40000}\n' >> "${TMP_BRAIN_DIR}/tps-worker/.system_generated/logs/transcript.jsonl"
out_tps_s2="$(printf '%s' '{"conversation_id":"tps-coord","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_NOW_MS=23000 HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tps_s2" "tok 277k" "swarm tok reflects worker surge"
assert_contains "$out_tps_s2" "tps 90.0" "coord tps unaffected by worker surge"

# Worker transcript shrinks / killed (must NOT trigger coord TPS rewind reset)
printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":1000,"output_tokens":500}\n' > "${TMP_BRAIN_DIR}/tps-worker/.system_generated/logs/transcript.jsonl"
out_tps_s3="$(printf '%s' '{"conversation_id":"tps-coord","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" STATUSLINE_NOW_MS=24000 HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_tps_s3" "tps 90.0" "coord tps unaffected by worker shrink"

echo "[13/13] Defensive edge cases (traversal, corrupt metadata, missing worker, cycles, CRLF)"
# Path traversal in conversation_id -> safely ignored, stdin fallback
out_trav="$(printf '%s' '{"conversation_id":"../etc/passwd","context_window":{"total_input_tokens":2000,"total_output_tokens":1000,"used_percentage":1.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_trav" "tok 3k" "traversal rejected safely"

# Corrupt members.json + corrupt subagent + missing worker + cycle cyc-a <-> cyc-b + CRLF blank lines
mk_conv_transcript "$TMP_BRAIN_DIR" "cyc-a" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":4000,"cache_read_tokens":5000,"output_tokens":1000}\r\n\r\n   \r\n'
mk_conv_transcript "$TMP_BRAIN_DIR" "cyc-b" \
$'{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","input_tokens":2000,"cache_read_tokens":2500,"output_tokens":500}\n'
mkdir -p "${TMP_BRAIN_DIR}/cyc-a/.system_generated/swarm" \
         "${TMP_BRAIN_DIR}/cyc-a/.system_generated/subagents" \
         "${TMP_BRAIN_DIR}/cyc-b/.system_generated/subagents"
printf '{corrupt-members\n' > "${TMP_BRAIN_DIR}/cyc-a/.system_generated/swarm/members.json"
printf '{corrupt-subagent\n' > "${TMP_BRAIN_DIR}/cyc-a/.system_generated/subagents/00_bad.json"
printf '{"conversationId":"cyc-b"}\n' > "${TMP_BRAIN_DIR}/cyc-a/.system_generated/subagents/01_cycb.json"
printf '{"conversationId":"missing-worker"}\n' > "${TMP_BRAIN_DIR}/cyc-a/.system_generated/subagents/02_missing.json"
printf '{"conversationId":"cyc-a"}\n' > "${TMP_BRAIN_DIR}/cyc-b/.system_generated/subagents/01_cyca.json"

out_cyc="$(printf '%s' '{"conversation_id":"cyc-a","context_window":{"total_input_tokens":1000,"total_output_tokens":1000,"used_percentage":1.0},"terminal_width":140}' | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_AGY_BRAIN_DIR="$TMP_BRAIN_DIR" HOME="/home/user" "$SCRIPT" | strip_ansi)"
assert_contains "$out_cyc" "tok 15k" "corrupt metadata + cycle + missing worker + CRLF handled cleanly"
assert_not_contains "$out_cyc" "jq:" "no jq error leakage"

echo "PASS: all agy statusline checks succeeded."
