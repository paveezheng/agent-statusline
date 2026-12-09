#!/bin/bash
# Grok status line:
#   <dir> │ ctx <used>% │ <session tokens> tok │ <branch> +<added> -<deleted>
# Missing payload fields are left out, not shown as zero.
# Git runs only when a branch is checked out. The count is lines added and
# deleted versus HEAD (staged and unstaged) plus lines in untracked text files.
# Stats are cached for a few seconds on state updates so a busy turn does not
# rescan the worktree every time. A refresh_interval run always recomputes.

c_dim=$'\033[2m'
c_reset=$'\033[0m'
c_bold=$'\033[1m'
c_cyan=$'\033[36m'
c_green=$'\033[32m'
c_red=$'\033[31m'
c_yellow=$'\033[33m'

export GIT_OPTIONAL_LOCKS=0
export GIT_TERMINAL_PROMPT=0

input=$(cat)
[ -n "$input" ] || exit 0

if ! command -v jq >/dev/null 2>&1; then
  printf '%s\n' 'statusline: jq not found'
  exit 0
fi

# Unit separator, not tab: bash treats tab as IFS whitespace and collapses
# empty fields, which would shift every value after a missing one.
if ! parsed=$(printf '%s' "$input" | jq -r '
  [
    (.workspace.current_dir // .cwd // ""),
    (.workspace.repo_root // ""),
    (.workspace.branch // ""),
    (if .context_window.used_percentage == null then "" else (.context_window.used_percentage | tostring) end),
    (if .context_window.auto_compact_threshold_percent == null then "" else (.context_window.auto_compact_threshold_percent | tostring) end),
    (if .context_window.session_input_tokens == null then "" else (.context_window.session_input_tokens | tostring) end),
    (if .context_window.session_output_tokens == null then "" else (.context_window.session_output_tokens | tostring) end),
    (.session_id // "none"),
    (.trigger // "state")
  ]
  | map(gsub("[\n\u001f]"; " "))
  | join("\u001f")
' 2>/dev/null); then
  printf '%s\n' 'statusline: could not read payload'
  exit 0
fi

IFS=$'\037' read -r current_dir repo_root branch pct threshold in_tok out_tok session_id trigger <<<"$parsed"

file_size() {
  stat -f %z "$1" 2>/dev/null || stat -c %s "$1" 2>/dev/null || echo 0
}

file_mtime() {
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1" 2>/dev/null || echo 0
}

fmt_tokens() {
  local n="$1"
  local whole frac scale label
  if [ "$n" -lt 1000 ]; then
    printf '%s' "$n"
    return
  fi
  if [ "$n" -lt 1000000 ]; then
    scale=1000
    label=k
  elif [ "$n" -lt 1000000000 ]; then
    scale=1000000
    label=M
  else
    scale=1000000000
    label=B
  fi
  whole=$((n / scale))
  frac=$(((n % scale) / (scale / 10)))
  if [ "$frac" -eq 0 ] || [ "$whole" -ge 100 ]; then
    printf '%s%s' "$whole" "$label"
  else
    printf '%s.%s%s' "$whole" "$frac" "$label"
  fi
}

dir_name() {
  local p="$1"
  local trimmed="${p%/}"
  if [ -z "$trimmed" ]; then
    printf '%s' "${p:-?}"
    return
  fi
  printf '%s' "${trimmed##*/}"
}

sum_numstat() {
  local added=0 deleted=0 a d rest
  while IFS=$'\t' read -r a d rest; do
    case "$a" in
      ''|*[!0-9]*) continue ;;
    esac
    case "$d" in
      ''|*[!0-9]*) continue ;;
    esac
    added=$((added + a))
    deleted=$((deleted + d))
  done
  printf '%s %s' "$added" "$deleted"
}

# stdin: NUL-separated paths relative to $1. stdout: "<added lines> <truncated 0|1>"
count_untracked() {
  local root="$1"
  local extra=0 count=0 truncated=0 f path size n raw stripped
  while IFS= read -r -d '' f; do
    count=$((count + 1))
    if [ "$count" -gt 400 ]; then
      truncated=1
      break
    fi
    path="$root/$f"
    [ -f "$path" ] || continue
    size=$(file_size "$path")
    [ "${size:-0}" -le 1048576 ] || continue
    # A NUL byte in the pattern is dropped by grep, so compare lengths instead.
    raw=$(head -c 8192 "$path" | wc -c | tr -d '[:space:]')
    stripped=$(head -c 8192 "$path" | tr -d '\000' | wc -c | tr -d '[:space:]')
    [ "$raw" = "$stripped" ] || continue
    n=$(wc -l < "$path" 2>/dev/null | tr -d '[:space:]')
    extra=$((extra + ${n:-0}))
  done
  printf '%s %s' "$extra" "$truncated"
}

compute_delta() {
  local root="$1"
  local numstat added deleted ut extra truncated
  numstat=$(git -C "$root" diff --numstat HEAD 2>/dev/null) || numstat=""
  read -r added deleted <<<"$(printf '%s\n' "$numstat" | sum_numstat)"
  ut=$(git -C "$root" ls-files --others --exclude-standard -z 2>/dev/null | count_untracked "$root")
  read -r extra truncated <<<"$ut"
  added=$((added + ${extra:-0}))
  printf '%s %s %s' "$added" "$deleted" "${truncated:-0}"
}

git_part() {
  local root="$1"
  local name="$2"
  local sid="$3"
  local why="$4"
  local safe cache_dir cache now age use_cache
  local cached_root added deleted truncated
  local plus_color minus_color ellipsis

  if [ -z "$root" ] || ! command -v git >/dev/null 2>&1 \
     || ! git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    printf '%s%s%s' "$c_cyan" "$name" "$c_reset"
    return 0
  fi

  safe=$(printf '%s' "$sid" | tr -cd 'A-Za-z0-9._-')
  [ -n "$safe" ] || safe="none"
  cache_dir="${STATUSLINE_CACHE_DIR:-/tmp}"
  cache="${cache_dir%/}/grok-statusline-$safe"
  use_cache=0
  if [ "$why" != "refresh_interval" ] && [ -f "$cache" ]; then
    now=$(date +%s)
    age=$((now - $(file_mtime "$cache")))
    if [ "$age" -lt 3 ]; then
      IFS=$'\t' read -r cached_root added deleted truncated < "$cache"
      case "$added$deleted$truncated" in
        *[!0-9]*) use_cache=0 ;;
        *)
          if [ "$cached_root" = "$root" ]; then
            use_cache=1
          fi
          ;;
      esac
    fi
  fi

  if [ "$use_cache" -ne 1 ]; then
    read -r added deleted truncated <<<"$(compute_delta "$root")"
    mkdir -p "$cache_dir" 2>/dev/null || true
    printf '%s\t%s\t%s\t%s\n' "$root" "$added" "$deleted" "$truncated" > "$cache" 2>/dev/null || true
  fi

  if [ "${added:-0}" -eq 0 ]; then
    plus_color=$c_dim
  else
    plus_color=$c_green
  fi
  if [ "${deleted:-0}" -eq 0 ]; then
    minus_color=$c_dim
  else
    minus_color=$c_red
  fi
  ellipsis=""
  if [ "${truncated:-0}" -eq 1 ]; then
    ellipsis="…"
  fi
  printf '%s%s%s %s+%s%s %s-%s%s%s' \
    "$c_cyan" "$name" "$c_reset" \
    "$plus_color" "$added" "$c_reset" \
    "$minus_color" "$deleted" "$c_reset" \
    "$ellipsis"
}

ctx_part() {
  local value="${1%%.*}"
  local limit="${2:-80}"
  local color="" reset=""
  limit="${limit%%.*}"
  [ -n "$limit" ] || limit=80
  if [ "$value" -ge 90 ] 2>/dev/null; then
    color=$c_red
    reset=$c_reset
  elif [ "$value" -ge "$limit" ] 2>/dev/null; then
    color=$c_yellow
    reset=$c_reset
  fi
  printf '%sctx%s %s%s%%%s' "$c_dim" "$c_reset" "$color" "$value" "$reset"
}

parts=()
parts+=("$(printf '%s%s%s' "$c_bold" "$(dir_name "$current_dir")" "$c_reset")")

if [ -n "$pct" ]; then
  parts+=("$(ctx_part "$pct" "$threshold")")
fi

case "$in_tok" in ''|*[!0-9]*) in_tok="" ;; esac
case "$out_tok" in ''|*[!0-9]*) out_tok="" ;; esac
if [ -n "$in_tok" ] || [ -n "$out_tok" ]; then
  total=$((${in_tok:-0} + ${out_tok:-0}))
  parts+=("$(printf '%s %stok%s' "$(fmt_tokens "$total")" "$c_dim" "$c_reset")")
fi

if [ -n "$branch" ]; then
  root="$repo_root"
  [ -n "$root" ] || root="$current_dir"
  parts+=("$(git_part "$root" "$branch" "$session_id" "$trigger")")
fi

line=""
sep="${c_dim} │ ${c_reset}"
for part in "${parts[@]}"; do
  if [ -z "$line" ]; then
    line="$part"
  else
    line="${line}${sep}${part}"
  fi
done

printf '%s\n' "$line"
