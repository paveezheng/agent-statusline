#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${ROOT_DIR}/agents/grok/statusline.sh"
SNIPPET="${ROOT_DIR}/agents/grok/config.snippet.toml"
FIXTURE="${ROOT_DIR}/tests/grok.json"

TMP_CACHE_DIR="$(mktemp -d)"
TMP_WORK_DIR="$(mktemp -d "/tmp/grok space test XXXXX")"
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

echo "[1/4] Fixture payload"
out_fixture="$(run_script "$(cat "$FIXTURE")" | strip_ansi)"
assert_contains "$out_fixture" "agent-statusline" "fixture dir"
assert_contains "$out_fixture" "ctx 42%" "fixture ctx"
assert_contains "$out_fixture" "149k tok" "fixture tok"
assert_contains "$out_fixture" "main" "fixture branch"

echo "[2/4] Empty input / empty JSON / malformed JSON"
out_empty="$(run_script "")"
[ -z "$out_empty" ] || {
  printf 'FAIL [empty-stdin]: expected empty output, got %q\n' "$out_empty" >&2
  exit 1
}

out_obj="$(run_script "{}" | strip_ansi)"
assert_contains "$out_obj" "?" "empty-obj"

out_bad="$(run_script "{invalid" | strip_ansi)"
assert_contains "$out_bad" "statusline: could not read payload" "bad-json"

echo "[3/4] Git repo with spaces, untracked text/binary handling, cache & thresholds"
NONGIT_DIR="${TMP_WORK_DIR}/non git dir"
mkdir -p "$NONGIT_DIR"
out_nongit="$(run_script "$(jq -n --arg d "$NONGIT_DIR" '{workspace:{current_dir:$d},context_window:{used_percentage:92,auto_compact_threshold_percent:80}}')" )"
assert_contains "$out_nongit" $'\033[31m92%' "critical ctx color"
assert_contains "$(printf '%s' "$out_nongit" | strip_ansi)" "non git dir │ ctx 92%" "non-git space dir"

GIT_DIR="${TMP_WORK_DIR}/git repo dir"
mkdir -p "$GIT_DIR"
git -C "$GIT_DIR" init -q -b main
git -C "$GIT_DIR" config user.email "test@example.com"
git -C "$GIT_DIR" config user.name "Test User"
printf 'line1\nline2\n' > "${GIT_DIR}/tracked.txt"
git -C "$GIT_DIR" add tracked.txt
git -C "$GIT_DIR" commit -q -m "init"
printf 'line1\nchanged\nadded\n' > "${GIT_DIR}/tracked.txt"
printf 'u1\nu2\nu3\n' > "${GIT_DIR}/notes.txt"
printf 'bin\0data\n' > "${GIT_DIR}/blob.bin"

payload_state="$(jq -n --arg d "$GIT_DIR" '{session_id:"grok-test-1",trigger:"state",workspace:{current_dir:$d,repo_root:$d,branch:"main"},context_window:{used_percentage:81,auto_compact_threshold_percent:80,session_input_tokens:1200,session_output_tokens:300}}')"
out_git_raw="$(run_script "$payload_state")"
assert_contains "$out_git_raw" $'\033[33m81%' "warn ctx color"
out_git="$(printf '%s' "$out_git_raw" | strip_ansi)"
assert_contains "$out_git" "git repo dir │ ctx 81% │ 1.5k tok │ main +5 -1" "git diff + untracked text (binary ignored)"

# Add another untracked line; state trigger hits 3s cache, refresh_interval recomputes
printf 'u4\n' >> "${GIT_DIR}/notes.txt"
out_cached="$(run_script "$payload_state" | strip_ansi)"
assert_contains "$out_cached" "main +5 -1" "state trigger uses cache"

payload_refresh="$(printf '%s' "$payload_state" | jq '.trigger = "refresh_interval"')"
out_refresh="$(run_script "$payload_refresh" | strip_ansi)"
assert_contains "$out_refresh" "main +6 -1" "refresh_interval recomputes"

echo "[4/4] Validate config.snippet.toml"
python3 - "$SNIPPET" <<'PY'
import sys, tomllib

with open(sys.argv[1], "rb") as f:
    data = tomllib.load(f)

sl = data.get("ui", {}).get("status_line")
assert isinstance(sl, dict), "missing [ui.status_line]"
assert sl.get("type") == "command", f"unexpected type: {sl.get('type')}"
cmd = sl.get("command", "")
assert isinstance(cmd, str) and cmd and "/Users/" not in cmd, f"invalid command: {cmd}"
assert isinstance(sl.get("refresh_interval"), int) and sl["refresh_interval"] > 0, "invalid refresh_interval"
PY

echo "PASS: all grok statusline checks succeeded."
