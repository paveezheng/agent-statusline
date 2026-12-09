#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/agents/claude/statusline.sh"
SNIPPET="${ROOT_DIR}/agents/claude/settings.snippet.json"
FIXTURE="${ROOT_DIR}/tests/claude.json"

TMP_CACHE_DIR="$(mktemp -d)"
TMP_WORK_DIR="$(mktemp -d "/tmp/claude space test XXXXX")"
trap 'rm -rf "$TMP_CACHE_DIR" "$TMP_WORK_DIR"' EXIT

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
  printf '%s' "$payload" | STATUSLINE_CACHE_DIR="$TMP_CACHE_DIR" "$SCRIPT"
}

echo "[1/5] Fixture payload + transcript tokens & TPS incremental cache"
TRANSCRIPT="${TMP_WORK_DIR}/transcript.jsonl"
cat > "$TRANSCRIPT" <<'EOF'
{"type":"assistant","sessionId":"00000000-0000-4000-8000-000000000002","timestamp":"2026-01-01T00:00:02.000Z","thinkingDurationMs":2000,"message":{"id":"msg_1","usage":{"input_tokens":10000,"output_tokens":200,"cache_creation_input_tokens":20000,"cache_read_input_tokens":120000}}}
{"type":"assistant","sessionId":"00000000-0000-4000-8000-000000000002","timestamp":"2026-01-01T00:00:04.000Z","message":{"id":"msg_1","usage":{"input_tokens":10000,"output_tokens":400,"cache_creation_input_tokens":20000,"cache_read_input_tokens":120000}}}
EOF

payload_with_transcript="$(jq --arg tp "$TRANSCRIPT" '. + {transcript_path: $tp}' "$FIXTURE")"
out_fixture="$(run_script "$payload_with_transcript" | strip_ansi)"
assert_contains "$out_fixture" "agent-statusline" "fixture dir"
assert_contains "$out_fixture" "Claude Opus" "fixture model"
assert_contains "$out_fixture" "xhigh" "fixture effort"
assert_contains "$out_fixture" "ctx 24%" "fixture ctx"
assert_contains "$out_fixture" "150K tok" "fixture total tokens"
assert_contains "$out_fixture" "100 t/s" "fixture tps"

# Append another reply and verify incremental cache picks it up
cat >> "$TRANSCRIPT" <<'EOF'
{"type":"assistant","sessionId":"00000000-0000-4000-8000-000000000002","timestamp":"2026-01-01T00:00:10.000Z","thinkingDurationMs":2000,"message":{"id":"msg_2","usage":{"input_tokens":50000,"output_tokens":200,"cache_creation_input_tokens":0,"cache_read_input_tokens":0}}}
EOF
out_append="$(run_script "$payload_with_transcript" | strip_ansi)"
assert_contains "$out_append" "201K tok" "incremental token total"

echo "[2/5] Context fallback calculation, thinking fallback, and float threshold color"
out_fallback="$(run_script '{"cwd":"/tmp","model":{"display_name":"Claude Sonnet"},"thinking":{"enabled":true},"context_window":{"total_input_tokens":250000,"context_window_size":1000000}}' | strip_ansi)"
assert_contains "$out_fallback" "Claude Sonnet" "fallback model"
assert_contains "$out_fallback" "think" "thinking fallback"
assert_contains "$out_fallback" "ctx 25%" "computed ctx pct"
assert_contains "$out_fallback" "— tok" "missing transcript placeholder"

out_float_raw="$(run_script '{"cwd":"/tmp","context_window":{"used_percentage":82.5}}')"
assert_contains "$out_float_raw" $'\033[2;31mctx 82.5%' "float high ctx red color"

echo "[3/5] Empty input / empty JSON / malformed JSON"
for label in "empty-stdin" "empty-obj" "bad-json"; do
  case "$label" in
    empty-stdin) payload="" ;;
    empty-obj) payload="{}" ;;
    bad-json) payload="{invalid" ;;
  esac
  out="$(run_script "$payload" | strip_ansi)"
  assert_contains "$out" "~ Claude — tok" "$label"
done

echo "[4/5] Git repo with spaces in path and non-git dir with spaces"
NONGIT_DIR="${TMP_WORK_DIR}/non git dir"
mkdir -p "$NONGIT_DIR"
out_nongit="$(run_script "$(jq -n --arg d "$NONGIT_DIR" '{cwd:$d,model:{display_name:"Claude"}}')" | strip_ansi)"
assert_contains "$out_nongit" "non git dir Claude" "non-git space dir"

GIT_DIR="${TMP_WORK_DIR}/git repo dir"
mkdir -p "$GIT_DIR"
git -C "$GIT_DIR" init -q -b main
git -C "$GIT_DIR" config user.email "test@example.com"
git -C "$GIT_DIR" config user.name "Test User"
printf 'line1\nline2\n' > "${GIT_DIR}/tracked.txt"
git -C "$GIT_DIR" add tracked.txt
git -C "$GIT_DIR" commit -q -m "init"
printf 'line1\nchanged\nadded\n' > "${GIT_DIR}/tracked.txt"
printf 'untracked\n' > "${GIT_DIR}/new.txt"

out_git="$(run_script "$(jq -n --arg d "$GIT_DIR" '{workspace:{current_dir:$d},model:{display_name:"Claude"}}')" | strip_ansi)"
assert_contains "$out_git" "git repo dir (main +2 -1 ?1)" "git diff and untracked"

echo "[5/5] Validate settings.snippet.json"
jq -e '.statusLine.type == "command" and (.statusLine.command | type == "string") and (.statusLine.command | contains("/Users/") | not)' "$SNIPPET" >/dev/null

echo "PASS: all claude statusline checks succeeded."
