#!/bin/bash
# Claude Code status line
# Reads the JSON payload Claude Code sends on stdin and prints a one-line
# status: current directory, git branch with working-tree changes (if any),
# model and effort, context window usage, session token total, and recent
# generation speed.
#
# Designed to be fault tolerant: any missing/unexpected field is simply
# omitted from the output rather than causing an error. This runs on every
# repaint, so it keeps its subprocess count down.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOKEN_HELPER="${SCRIPT_DIR}/statusline-session-tokens.py"

input=$(cat)

# --- Payload fields (a single jq call) --------------------------------------
# Fields are joined with 0x1f rather than tab: IFS whitespace would collapse
# runs of tabs and shift every field after an empty one.
model_name=""
current_dir=""
effort_level=""
thinking_enabled=""
context_pct=""
total_input=""
window_size=""

if [ -n "$input" ] && command -v jq >/dev/null 2>&1; then
  IFS=$'\x1f' read -r model_name current_dir effort_level thinking_enabled \
    context_pct total_input window_size < <(
    printf '%s' "$input" | jq -r '[
      .model.display_name // "",
      .workspace.current_dir // .cwd // "",
      .effort.level // "",
      .thinking.enabled // "",
      .context_window.used_percentage // "",
      .context_window.total_input_tokens // "",
      .context_window.context_window_size // ""
    ] | map(tostring) | join("\u001f")' 2>/dev/null
  )
fi

[ -z "$model_name" ] && model_name="Claude"

dir_name=""
if [ -n "${current_dir:-}" ]; then
  dir_name=$(basename -- "$current_dir" 2>/dev/null)
fi
[ -z "$dir_name" ] && dir_name="~"

# --- Git branch and changes (best effort, never fatal, skip optional locks) -
git_branch=""
git_added=0
git_removed=0
git_untracked=0
if [ -n "$current_dir" ] && [ -d "$current_dir" ] && command -v git >/dev/null 2>&1; then
  # One call for the branch and the untracked count. It also stands in for the
  # "is this a repository" test: outside one, git fails and prints nothing.
  git_status=$(git -C "$current_dir" --no-optional-locks status \
    --porcelain=v2 --branch --untracked-files=all 2>/dev/null)
  if [ -n "$git_status" ]; then
    git_oid=""
    while IFS= read -r git_line; do
      case "$git_line" in
        '# branch.head '*) git_branch=${git_line#'# branch.head '} ;;
        '# branch.oid '*) git_oid=${git_line#'# branch.oid '} ;;
        '? '*) git_untracked=$((git_untracked + 1)) ;;
      esac
    done <<< "$git_status"
    # "(detached)" is not a usable label; the object name is.
    case "$git_branch" in
      ""|"(detached)") git_branch=${git_oid:0:7} ;;
    esac

    # Staged + unstaged line changes against HEAD. A repository without commits
    # has no HEAD yet, so diff against the empty tree instead.
    git_numstat=$(git -C "$current_dir" --no-optional-locks diff --numstat HEAD 2>/dev/null) \
      || git_numstat=$(git -C "$current_dir" --no-optional-locks diff --numstat \
           "$(git -C "$current_dir" hash-object -t tree /dev/null 2>/dev/null)" 2>/dev/null)
    # Binary files report "-" instead of line counts and are skipped.
    read -r git_added git_removed <<< "$(printf '%s\n' "$git_numstat" \
      | awk '$1 != "-" { a += $1; r += $2 } END { print a + 0, r + 0 }')"
  fi
fi

# --- Reasoning effort / thinking depth ------------------------------------
effort_str=""
if [ -n "$effort_level" ]; then
  effort_str="$effort_level"
elif [ "$thinking_enabled" = "true" ]; then
  effort_str="think"
fi

# --- Context window usage ------------------------------------------------
# Prefer the pre-calculated percentage Claude Code already provides, and fall
# back to computing it when that field is missing (older versions, or before
# the first response of a session).
if [ -z "$context_pct" ] || [ "$context_pct" = "null" ]; then
  if [ -n "$total_input" ] && [ "$total_input" != "null" ] \
     && [ -n "$window_size" ] && [ "$window_size" != "null" ] && [ "$window_size" != "0" ]; then
    context_pct=$(awk -v u="$total_input" -v w="$window_size" 'BEGIN { printf "%.0f", (u / w) * 100 }' 2>/dev/null)
  fi
fi

context_str=""
if [ -n "$context_pct" ] && [ "$context_pct" != "null" ]; then
  context_str=$(printf "ctx %s%%" "$context_pct")
fi

# --- Colors (dim variants, status line renders on a dimmed background) --
RESET=$'\033[0m'
C_MODEL=$'\033[2;33m'
C_DIR=$'\033[2;36m'
C_GIT=$'\033[2;35m'
C_GIT_ADD=$'\033[2;32m'
C_GIT_DEL=$'\033[2;31m'
C_GIT_NEW=$'\033[2;33m'
C_CTX_OK=$'\033[2;32m'
C_CTX_WARN=$'\033[2;33m'
C_CTX_HIGH=$'\033[2;31m'
C_EFFORT=$'\033[2;34m'

C_CTX="$C_CTX_OK"
if [ -n "$context_pct" ] && [ "$context_pct" != "null" ]; then
  context_pct_int="${context_pct%%.*}"
  if [ "$context_pct_int" -ge 80 ] 2>/dev/null; then
    C_CTX="$C_CTX_HIGH"
  elif [ "$context_pct_int" -ge 50 ] 2>/dev/null; then
    C_CTX="$C_CTX_WARN"
  fi
fi

# --- Assemble output -----------------------------------------------------
line=$(printf "%s%s%s" "$C_DIR" "$dir_name" "$RESET")

if [ -n "$git_branch" ]; then
  git_str=$(printf "%s(%s" "$C_GIT" "$git_branch")
  if [ "$git_added" -gt 0 ] 2>/dev/null || [ "$git_removed" -gt 0 ] 2>/dev/null; then
    git_str=$(printf "%s %s+%s %s-%s" "$git_str" "$C_GIT_ADD" "$git_added" "$C_GIT_DEL" "$git_removed")
  fi
  if [ "$git_untracked" -gt 0 ] 2>/dev/null; then
    git_str=$(printf "%s %s?%s" "$git_str" "$C_GIT_NEW" "$git_untracked")
  fi
  line=$(printf "%s %s%s)%s" "$line" "$git_str" "$C_GIT" "$RESET")
fi

line=$(printf "%s %s%s%s" "$line" "$C_MODEL" "$model_name" "$RESET")

if [ -n "$effort_str" ]; then
  line=$(printf "%s %s%s%s" "$line" "$C_EFFORT" "$effort_str" "$RESET")
fi

if [ -n "$context_str" ]; then
  line=$(printf "%s %s%s%s" "$line" "$C_CTX" "$context_str" "$RESET")
fi

# Session-wide reported tokens (including cache reads/writes) and recent
# generation speed, kept last.
tokens_str=""
tps_str=""
if [ -n "$input" ] && [ -f "$TOKEN_HELPER" ] && command -v python3 >/dev/null 2>&1; then
  IFS=$'\t' read -r tokens_str tps_str < <(
    printf '%s' "$input" | python3 "$TOKEN_HELPER" 2>/dev/null
  )
fi
[ -z "$tokens_str" ] && tokens_str="—"
line=$(printf "%s %s%s tok%s" "$line" "$C_DIR" "$tokens_str" "$RESET")
if [ -n "$tps_str" ]; then
  line=$(printf "%s %s%s t/s%s" "$line" "$C_DIR" "$tps_str" "$RESET")
fi

printf "%s\n" "$line"
