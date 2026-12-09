#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/agents/agy/statusline.sh"
FIXTURE="${ROOT_DIR}/tests/agy.json"

TMP_STATE_DIR="$(mktemp -d)"
TMP_NONGIT_DIR="$(mktemp -d "/tmp/agy space test XXXXX")"
trap 'rm -rf "$TMP_STATE_DIR" "$TMP_NONGIT_DIR"' EXIT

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

run_script() {
  local payload="$1"
  local now_ms="${2:-}"
  if [ -n "$now_ms" ]; then
    printf '%s' "$payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" STATUSLINE_NOW_MS="$now_ms" HOME="/home/user" "$SCRIPT"
  else
    printf '%s' "$payload" | STATUSLINE_STATE_DIR="$TMP_STATE_DIR" HOME="/home/user" "$SCRIPT"
  fi
}

echo "[1/5] Fixture payload (wide=140)"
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

echo "[2/5] Empty input / empty JSON / malformed JSON"
for label in "empty-stdin" "empty-obj" "bad-json"; do
  case "$label" in
    empty-stdin) payload="" ;;
    empty-obj) payload="{}" ;;
    bad-json) payload="{invalid" ;;
  esac
  out="$(run_script "$payload" | strip_ansi)"
  assert_contains "$out" "ctx " "$label"
done

echo "[3/5] Non-git directory with spaces"
out_space="$(run_script "{\"cwd\":\"${TMP_NONGIT_DIR}\",\"context_window\":{\"used_percentage\":12.5},\"model\":{\"display_name\":\"Gemini 4\"},\"terminal_width\":120}" | strip_ansi)"
assert_contains "$out_space" "$(basename "$TMP_NONGIT_DIR")" "space dir"

echo "[4/5] Responsive widths (medium=90, narrow=70)"
out_med="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 90/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_med" "╭─ " "medium border top"
assert_contains "$out_med" "╰─ " "medium border bottom"

out_narrow="$(run_script "$(sed 's/"terminal_width": 140/"terminal_width": 70/' "$FIXTURE")" | strip_ansi)"
assert_contains "$out_narrow" "agent-statusline main*" "narrow line1"

echo "[5/5] TPS state machine (placed after SB)"
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1000},"terminal_width":140}' 1000 >/dev/null
run_script '{"conversation_id":"test-tps","agent_state":"working","context_window":{"total_output_tokens":1080},"terminal_width":140}' 2000 >/dev/null
out_tps="$(run_script '{"conversation_id":"test-tps","agent_state":"idle","context_window":{"total_output_tokens":1170},"terminal_width":140}' 3000 | strip_ansi)"
assert_contains "$out_tps" "SB off tps 90.0" "tps after SB"

echo "PASS: all agy statusline checks succeeded."
