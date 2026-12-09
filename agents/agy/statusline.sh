#!/bin/bash
set -uo pipefail
shopt -s extglob

# ─── ANSI Helpers (Standard 16-color palette only) ───────────────────────────
R=$'\033[0m'         # Reset
B=$'\033[1m'         # Bold
D=$'\033[2m'         # Dim
I=$'\033[3m'         # Italic

# Foreground accents (Standard 16 colors)
FG_BLACK=$'\033[30m'
FG_RED=$'\033[31m'
FG_GREEN=$'\033[32m'
FG_YELLOW=$'\033[33m'
FG_BLUE=$'\033[34m'
FG_MAGENTA=$'\033[35m'
FG_CYAN=$'\033[36m'
FG_WHITE=$'\033[37m'

FG_GRAY=$'\033[90m'
FG_BRIGHT_RED=$'\033[91m'
FG_BRIGHT_GREEN=$'\033[92m'
FG_BRIGHT_YELLOW=$'\033[93m'
FG_BRIGHT_BLUE=$'\033[94m'
FG_BRIGHT_MAGENTA=$'\033[95m'
FG_BRIGHT_CYAN=$'\033[96m'
FG_BRIGHT_WHITE=$'\033[97m'

# Number Highlight Color
NUM_COLOR="${FG_BRIGHT_WHITE}${B}"

# ─── Helpers ─────────────────────────────────────────────────────────────────
join_with() {
  local sep="$1"
  shift
  local out="" seg
  for seg in "$@"; do
    if [ -n "$seg" ]; then
      if [ -n "$out" ]; then
        out="${out}${sep}${seg}"
      else
        out="$seg"
      fi
    fi
  done
  printf '%s' "$out"
}

visible_len() {
  local clean="${1//$'\033'\[*([0-9;])m/}"
  printf '%d' "${#clean}"
}

align_line() {
  local left="$1"
  local right="$2"
  local width="$3"
  local fallback_sep="$4"

  if [ -z "$right" ]; then
    printf '%s' "$left"
    return
  fi
  if [ -z "$left" ]; then
    printf '%s' "$right"
    return
  fi

  local clean_l="${left//$'\033'\[*([0-9;])m/}"
  local clean_r="${right//$'\033'\[*([0-9;])m/}"
  local gap=$((width - ${#clean_l} - ${#clean_r}))

  if [ "$gap" -ge 1 ]; then
    local pad
    printf -v pad '%*s' "$gap" ''
    printf '%s%s%s' "$left" "$pad" "$right"
  else
    printf '%s%s%s' "$left" "$fallback_sep" "$right"
  fi
}

abbreviate_path() {
  local p="$1"
  while [ "${#p}" -gt 1 ] && [[ "$p" == */ ]]; do
    p="${p%/}"
  done

  if [ "$p" = "~" ] || [ "$p" = "/" ]; then
    printf '%s' "$p"
    return
  fi

  local prefix=""
  local rest="$p"
  if [[ "$p" == "~/"* ]]; then
    prefix="~/"
    rest="${p#"~/"}"
  elif [[ "$p" == "/"* ]]; then
    prefix="/"
    rest="${p#"/"}"
  fi

  local -a parts=()
  IFS='/' read -r -a parts <<< "$rest"
  local n=${#parts[@]}
  if [ "$n" -le 1 ]; then
    printf '%s%s' "$prefix" "$rest"
    return
  fi

  local out="$prefix"
  local i part
  for ((i = 0; i < n - 1; i++)); do
    part="${parts[i]}"
    if [ -z "$part" ]; then
      continue
    elif [[ "$part" == .* ]] && [ "${#part}" -gt 1 ]; then
      out="${out}${part:0:2}/"
    else
      out="${out}${part:0:1}/"
    fi
  done
  out="${out}${parts[n-1]}"
  printf '%s' "$out"
}

human_tokens() {
  local n="${1:-0}"
  [[ "$n" =~ ^[0-9]+$ ]] || n=0
  if [ "$n" -eq 1048576 ] || [ "$n" -eq 1000000 ]; then
    printf '1M'
  elif [ "$n" -ge 999500 ]; then
    if [ $((n % 1048576)) -eq 0 ]; then
      printf '%dM' $((n / 1048576))
    elif [ $((n % 1000000)) -eq 0 ]; then
      printf '%dM' $((n / 1000000))
    else
      local tenths=$(( (n + 50000) / 100000 ))
      if [ $((tenths % 10)) -eq 0 ]; then
        printf '%dM' $((tenths / 10))
      else
        printf '%d.%dM' $((tenths / 10)) $((tenths % 10))
      fi
    fi
  elif [ "$n" -ge 100000 ]; then
    printf '%dk' $(( (n + 500) / 1000 ))
  elif [ "$n" -ge 1000 ]; then
    local tenths=$(( (n + 50) / 100 ))
    if [ $((tenths % 10)) -eq 0 ]; then
      printf '%dk' $((tenths / 10))
    else
      printf '%d.%dk' $((tenths / 10)) $((tenths % 10))
    fi
  else
    printf '%d' "$n"
  fi
}

now_ms() {
  if [[ "${STATUSLINE_NOW_MS:-}" =~ ^[0-9]+$ ]]; then
    printf '%s' "$STATUSLINE_NOW_MS"
    return
  fi
  if [ -n "${EPOCHREALTIME:-}" ]; then
    local s="${EPOCHREALTIME%.*}"
    local us="${EPOCHREALTIME#*.}000"
    printf '%d' $(( s * 1000 + 10#${us:0:3} ))
  else
    local t
    t=$(date +%s%3N 2>/dev/null || true)
    if [[ "$t" =~ ^[0-9]+$ ]]; then
      printf '%s' "$t"
    else
      printf '%d' $(( $(date +%s) * 1000 ))
    fi
  fi
}

is_gen_state() {
  case "$1" in
    working|thinking) return 0 ;;
    *) return 1 ;;
  esac
}

calc_tps_x10() {
  local d_tok="$1" d_ms="$2"
  if [ "$d_tok" -ge 15 ] && [ "$d_ms" -ge 350 ]; then
    local v=$(( (d_tok * 10000 + d_ms / 2) / d_ms ))
    if [ "$v" -ge 1 ] && [ "$v" -le 50000 ]; then
      printf '%d' "$v"
      return 0
    fi
  fi
  return 1
}

# ─── Parse JSON from stdin (Single jq pass for performance) ──────────────────
INPUT=$(cat || true)
[ -z "$INPUT" ] && INPUT="{}"

CWD=""
CONV_ID=""
AGENT_STATE="idle"
USED_PCT="0"
SESSION_TOKENS="0"
OUT_TOKENS="0"
VCS_BRANCH=""
VCS_DIRTY=""
CYCLE_MODE=""
SANDBOX="false"
ARTIFACTS="0"
SUBAGENTS="0"
BG_TASKS="0"
MODEL=""
COLS="0"

if command -v jq >/dev/null 2>&1; then
  PARSED=$(
    printf '%s' "$INPUT" | jq -r '
      (.workspace.current_dir // .cwd // ""),
      (.conversation_id // .session_id // ""),
      (.agent_state // "idle"),
      (.context_window.used_percentage // 0),
      (((.context_window.total_input_tokens // 0) + (.context_window.total_output_tokens // 0)) | floor),
      ((.context_window.total_output_tokens // 0) | floor),
      (.vcs.branch // ""),
      (if .vcs.dirty == null then "" else (.vcs.dirty | tostring) end),
      (.cycle_mode // ""),
      (.sandbox.enabled // false),
      (.artifact_count // 0),
      (if .subagents | type == "array" then (.subagents | length) else 0 end),
      (.task_count // 0),
      (.model.display_name // ""),
      (if (.terminal_width // 0) > 0 then .terminal_width else 0 end)
    ' 2>/dev/null || true
  )

  if [ -n "$PARSED" ]; then
    {
      IFS= read -r CWD || true
      IFS= read -r CONV_ID || true
      IFS= read -r AGENT_STATE || true
      IFS= read -r USED_PCT || true
      IFS= read -r SESSION_TOKENS || true
      IFS= read -r OUT_TOKENS || true
      IFS= read -r VCS_BRANCH || true
      IFS= read -r VCS_DIRTY || true
      IFS= read -r CYCLE_MODE || true
      IFS= read -r SANDBOX || true
      IFS= read -r ARTIFACTS || true
      IFS= read -r SUBAGENTS || true
      IFS= read -r BG_TASKS || true
      IFS= read -r MODEL || true
      IFS= read -r COLS || true
    } <<< "$PARSED"
  fi
fi

# Sanitize numeric values
USED_PCT=${USED_PCT:-0}
[[ "$SESSION_TOKENS" =~ ^[0-9]+$ ]] || SESSION_TOKENS=0
[[ "$OUT_TOKENS" =~ ^[0-9]+$ ]] || OUT_TOKENS=0
[[ "$ARTIFACTS" =~ ^[0-9]+$ ]] || ARTIFACTS=0
[[ "$SUBAGENTS" =~ ^[0-9]+$ ]] || SUBAGENTS=0
[[ "$BG_TASKS" =~ ^[0-9]+$ ]] || BG_TASKS=0
if ! [[ "$COLS" =~ ^[0-9]+$ ]] || [ "$COLS" -le 0 ]; then
  if [[ "${COLUMNS:-}" =~ ^[0-9]+$ ]] && [ "${COLUMNS:-0}" -gt 0 ]; then
    COLS="$COLUMNS"
  else
    COLS=80
  fi
fi

# ─── TPS State Machine (tracks working/thinking duration only) ───────────────
LAST_TPS_X10=0
if [ -n "$CONV_ID" ]; then
  NOW_MS=$(now_ms)
  SAFE_CONV_ID="${CONV_ID//[^a-zA-Z0-9_-]/_}"
  STATE_DIR="${STATUSLINE_STATE_DIR:-${XDG_RUNTIME_DIR:-/tmp}/agent-statusline-${UID:-$(id -u)}}"
  STATE_FILE="${STATE_DIR}/agy_tps_${SAFE_CONV_ID}.state"

  PREV_STATE=""
  WORK_START_MS=0
  WORK_START_TOK=0
  WORK_END_MS=0
  FIRST_TOK_MS=0
  FIRST_TOK_VAL=0
  LAST_TOK_MS=0
  PREV_OUT_TOK="$OUT_TOKENS"
  LAST_TPS_X10=0

  if [ -r "$STATE_FILE" ]; then
    read -r PREV_STATE WORK_START_MS WORK_START_TOK WORK_END_MS FIRST_TOK_MS FIRST_TOK_VAL LAST_TOK_MS PREV_OUT_TOK LAST_TPS_X10 < "$STATE_FILE" 2>/dev/null || true
    [[ "$WORK_START_MS" =~ ^[0-9]+$ ]] || WORK_START_MS=0
    [[ "$WORK_START_TOK" =~ ^[0-9]+$ ]] || WORK_START_TOK=0
    [[ "$WORK_END_MS" =~ ^[0-9]+$ ]] || WORK_END_MS=0
    [[ "$FIRST_TOK_MS" =~ ^[0-9]+$ ]] || FIRST_TOK_MS=0
    [[ "$FIRST_TOK_VAL" =~ ^[0-9]+$ ]] || FIRST_TOK_VAL=0
    [[ "$LAST_TOK_MS" =~ ^[0-9]+$ ]] || LAST_TOK_MS=0
    [[ "$PREV_OUT_TOK" =~ ^[0-9]+$ ]] || PREV_OUT_TOK="$OUT_TOKENS"
    [[ "$LAST_TPS_X10" =~ ^[0-9]+$ ]] || LAST_TPS_X10=0
  fi

  # Handle session clear / rewind
  if [ "$OUT_TOKENS" -lt "$PREV_OUT_TOK" ]; then
    WORK_START_MS=0
    WORK_START_TOK="$OUT_TOKENS"
    WORK_END_MS=0
    FIRST_TOK_MS=0
    FIRST_TOK_VAL=0
    LAST_TOK_MS=0
    PREV_OUT_TOK="$OUT_TOKENS"
    LAST_TPS_X10=0
  fi

  PREV_GEN=0
  is_gen_state "$PREV_STATE" && PREV_GEN=1
  CURR_GEN=0
  is_gen_state "$AGENT_STATE" && CURR_GEN=1

  if [ "$CURR_GEN" -eq 1 ]; then
    if [ "$PREV_GEN" -eq 0 ]; then
      # Settle any pending late-flush burst before starting a new burst
      if [ "$WORK_START_MS" -gt 0 ] && [ "$WORK_END_MS" -gt 0 ] && [ "$OUT_TOKENS" -gt "$WORK_START_TOK" ] && [ $((NOW_MS - WORK_END_MS)) -le 3000 ]; then
        if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - WORK_START_TOK)) $((WORK_END_MS - WORK_START_MS))); then
          LAST_TPS_X10="$NEW_TPS"
        fi
      fi
      WORK_START_MS="$NOW_MS"
      WORK_START_TOK="$OUT_TOKENS"
      WORK_END_MS=0
      FIRST_TOK_MS=0
      FIRST_TOK_VAL=0
      LAST_TOK_MS=0
    elif [ "$WORK_START_MS" -gt 0 ] && [ "$OUT_TOKENS" -gt "$PREV_OUT_TOK" ]; then
      LAST_TOK_MS="$NOW_MS"
      if [ "$FIRST_TOK_MS" -eq 0 ]; then
        FIRST_TOK_MS="$NOW_MS"
        FIRST_TOK_VAL="$OUT_TOKENS"
        if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - WORK_START_TOK)) $((NOW_MS - WORK_START_MS))); then
          LAST_TPS_X10="$NEW_TPS"
        fi
      else
        if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - FIRST_TOK_VAL)) $((NOW_MS - FIRST_TOK_MS))); then
          LAST_TPS_X10="$NEW_TPS"
        fi
      fi
    fi
  else
    if [ "$PREV_GEN" -eq 1 ] && [ "$WORK_START_MS" -gt 0 ]; then
      [ "$OUT_TOKENS" -gt "$PREV_OUT_TOK" ] && LAST_TOK_MS="$NOW_MS"
      if [ "$OUT_TOKENS" -gt "$WORK_START_TOK" ]; then
        SETTLED=0
        if [ "$FIRST_TOK_MS" -gt 0 ] && [ "$OUT_TOKENS" -gt "$FIRST_TOK_VAL" ] && [ "$LAST_TOK_MS" -gt "$FIRST_TOK_MS" ]; then
          if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - FIRST_TOK_VAL)) $((LAST_TOK_MS - FIRST_TOK_MS))); then
            LAST_TPS_X10="$NEW_TPS"
            SETTLED=1
          fi
        fi
        if [ "$SETTLED" -eq 0 ]; then
          END_REF="$NOW_MS"
          [ "$LAST_TOK_MS" -gt "$WORK_START_MS" ] && END_REF="$LAST_TOK_MS"
          if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - WORK_START_TOK)) $((END_REF - WORK_START_MS))); then
            LAST_TPS_X10="$NEW_TPS"
          fi
        fi
        WORK_START_MS=0
        WORK_END_MS=0
        FIRST_TOK_MS=0
        FIRST_TOK_VAL=0
        LAST_TOK_MS=0
      else
        # Freeze working end time while waiting briefly for late usage flush
        WORK_END_MS="$NOW_MS"
      fi
    elif [ "$WORK_START_MS" -gt 0 ] && [ "$WORK_END_MS" -gt 0 ]; then
      if [ "$OUT_TOKENS" -gt "$WORK_START_TOK" ] && [ $((NOW_MS - WORK_END_MS)) -le 3000 ]; then
        if NEW_TPS=$(calc_tps_x10 $((OUT_TOKENS - WORK_START_TOK)) $((WORK_END_MS - WORK_START_MS))); then
          LAST_TPS_X10="$NEW_TPS"
        fi
        WORK_START_MS=0
        WORK_END_MS=0
        FIRST_TOK_MS=0
        FIRST_TOK_VAL=0
        LAST_TOK_MS=0
      elif [ $((NOW_MS - WORK_END_MS)) -gt 3000 ]; then
        WORK_START_MS=0
        WORK_END_MS=0
        FIRST_TOK_MS=0
        FIRST_TOK_VAL=0
        LAST_TOK_MS=0
      fi
    fi
  fi

  mkdir -p "$STATE_DIR" 2>/dev/null && chmod 700 "$STATE_DIR" 2>/dev/null || true
  TMP_STATE="${STATE_FILE}.tmp.$$"
  if printf '%s %d %d %d %d %d %d %d %d\n' \
    "${AGENT_STATE:-idle}" "$WORK_START_MS" "$WORK_START_TOK" "$WORK_END_MS" \
    "$FIRST_TOK_MS" "$FIRST_TOK_VAL" "$LAST_TOK_MS" "$OUT_TOKENS" "$LAST_TPS_X10" \
    > "$TMP_STATE" 2>/dev/null; then
    mv -f "$TMP_STATE" "$STATE_FILE" 2>/dev/null || rm -f "$TMP_STATE" 2>/dev/null || true
  fi
fi

# ─── Computed Values ─────────────────────────────────────────────────────────
PCT_FMT=$(LC_NUMERIC=C printf "%.1f" "$USED_PCT" 2>/dev/null || echo "0.0")
PCT_INT=${PCT_FMT%.*}
[[ "$PCT_INT" =~ ^[0-9]+$ ]] || PCT_INT=0

# ─── CWD Display (Fish-style parent initial abbreviation) ────────────────────
CWD_DISPLAY=""
CWD_SHORT=""
if [ -n "$CWD" ]; then
  if [ -n "${HOME:-}" ] && [ "$CWD" = "$HOME" ]; then
    CWD_TILDE="~"
  elif [ -n "${HOME:-}" ] && [[ "$CWD" == "$HOME/"* ]]; then
    CWD_TILDE="~/${CWD#"$HOME/"}"
  else
    CWD_TILDE="$CWD"
  fi
  CWD_DISPLAY=$(abbreviate_path "$CWD_TILDE")
  CWD_SHORT="${CWD_TILDE##*/}"
  [ -z "$CWD_SHORT" ] && CWD_SHORT="$CWD_TILDE"
fi

# ─── Git Branch, Dirty Status & Diff Stats (JSON first, fast git fallback) ───
GIT_ADD=0
GIT_DEL=0
if [ -n "$CWD" ] && [ -d "$CWD" ] && command -v git >/dev/null 2>&1; then
  if [ -z "$VCS_BRANCH" ]; then
    VCS_BRANCH=$(git -C "$CWD" --no-optional-locks symbolic-ref --short HEAD 2>/dev/null \
      || git -C "$CWD" --no-optional-locks rev-parse --short HEAD 2>/dev/null \
      || true)
  fi
  if [ -n "$VCS_BRANCH" ]; then
    if [ -z "$VCS_DIRTY" ]; then
      if [ -n "$(git -C "$CWD" --no-optional-locks status --porcelain --untracked-files=normal 2>/dev/null | head -n 1)" ]; then
        VCS_DIRTY="true"
      else
        VCS_DIRTY="false"
      fi
    fi
    if [ "$VCS_DIRTY" = "true" ]; then
      NUMSTAT=$(git -C "$CWD" --no-optional-locks diff HEAD --numstat 2>/dev/null \
        || git -C "$CWD" --no-optional-locks diff --cached --numstat 2>/dev/null \
        || true)
      if [ -n "$NUMSTAT" ]; then
        read -r GIT_ADD GIT_DEL <<< "$(
          printf '%s\n' "$NUMSTAT" | awk '
            $1 ~ /^[0-9]+$/ { add += $1 }
            $2 ~ /^[0-9]+$/ { del += $2 }
            END { printf "%d %d\n", add + 0, del + 0 }
          '
        )"
      fi
    fi
  fi
fi

[[ "$GIT_ADD" =~ ^[0-9]+$ ]] || GIT_ADD=0
[[ "$GIT_DEL" =~ ^[0-9]+$ ]] || GIT_DEL=0

# ─── Build Left Segments (cwd / git) & Right Segment (model) ─────────────────
SEP=" "

CWD_SEG=""
CWD_SEG_SHORT=""
if [ -n "$CWD_DISPLAY" ]; then
  CWD_SEG="${FG_BRIGHT_CYAN}${B}${CWD_DISPLAY}${R}"
  CWD_SEG_SHORT="${FG_BRIGHT_CYAN}${B}${CWD_SHORT}${R}"
fi

GIT_SEG=""
if [ -n "$VCS_BRANCH" ]; then
  if [ "$VCS_DIRTY" = "true" ]; then
    GIT_SEG="${FG_BRIGHT_YELLOW}${VCS_BRANCH}*${R}"
  else
    GIT_SEG="${FG_BRIGHT_BLUE}${VCS_BRANCH}${R}"
  fi
  [ "$GIT_ADD" -gt 0 ] && GIT_SEG="${GIT_SEG} ${FG_BRIGHT_GREEN}+${GIT_ADD}${R}"
  [ "$GIT_DEL" -gt 0 ] && GIT_SEG="${GIT_SEG} ${FG_BRIGHT_RED}-${GIT_DEL}${R}"
fi

MODE_SEG=""
case "$CYCLE_MODE" in
  "")
    [ -n "$MODEL" ] && MODE_SEG="${FG_GRAY}default${R}"
    ;;
  default)      MODE_SEG="${FG_GRAY}default${R}" ;;
  auto)         MODE_SEG="${FG_BRIGHT_GREEN}auto${R}" ;;
  accept-edits) MODE_SEG="${FG_BRIGHT_CYAN}accept-edits${R}" ;;
  plan)         MODE_SEG="${FG_BRIGHT_YELLOW}plan${R}" ;;
  *)            MODE_SEG="${FG_GRAY}${CYCLE_MODE}${R}" ;;
esac

MODEL_SEG=""
if [ -n "$MODEL" ]; then
  MODEL_SEG="${FG_BRIGHT_MAGENTA}${I}${MODEL}${R}"
fi

RIGHT_SEG=$(join_with " " "$MODE_SEG" "$MODEL_SEG")

# ─── Sandbox Badge ───────────────────────────────────────────────────────────
if [ "$SANDBOX" = "true" ]; then
  SB="${FG_GRAY}SB ${FG_BRIGHT_GREEN}${B}ON${R}"
else
  SB="${FG_GRAY}SB off${R}"
fi

# ─── Context Bar (15 segments, fine-grain Unicode) ────────────────────────────
BAR_LEN=15
FILLED=$((PCT_INT * BAR_LEN / 100))
REMAINDER=$(( (PCT_INT * BAR_LEN) % 100 ))

if [ "$PCT_INT" -ge 90 ]; then
  BAR_COLOR="$FG_BRIGHT_RED"
elif [ "$PCT_INT" -ge 60 ]; then
  BAR_COLOR="$FG_BRIGHT_YELLOW"
else
  BAR_COLOR="$FG_BRIGHT_WHITE"
fi

BAR=""
for ((i = 0; i < BAR_LEN; i++)); do
  if [ "$i" -lt "$FILLED" ]; then
    BAR="${BAR}█"
  elif [ "$i" -eq "$FILLED" ]; then
    if [ "$REMAINDER" -ge 75 ]; then
      BAR="${BAR}▓"
    elif [ "$REMAINDER" -ge 50 ]; then
      BAR="${BAR}▒"
    elif [ "$REMAINDER" -ge 25 ]; then
      BAR="${BAR}░"
    else
      BAR="${BAR}·"
    fi
  else
    BAR="${BAR}·"
  fi
done

# ─── Stats (initial labels + hide zero counts) ───────────────────────────────
CTX="${FG_GRAY}ctx ${BAR_COLOR}${BAR} ${NUM_COLOR}${PCT_FMT}%${R}"
TOK_FMT="${FG_GRAY}tok ${NUM_COLOR}$(human_tokens "$SESSION_TOKENS")${R}"

TPS_FMT=""
if [ "$LAST_TPS_X10" -gt 0 ]; then
  if [ "$LAST_TPS_X10" -ge 1000 ]; then
    TPS_STR="$(( (LAST_TPS_X10 + 5) / 10 ))"
  else
    TPS_STR="$(( LAST_TPS_X10 / 10 )).$(( LAST_TPS_X10 % 10 ))"
  fi
  TPS_FMT="${FG_GRAY}tps ${NUM_COLOR}${TPS_STR}${R}"
fi

ART_FMT=""
[ "$ARTIFACTS" -gt 0 ] && ART_FMT="${FG_GRAY}A ${NUM_COLOR}${ARTIFACTS}${R}"

SUB_FMT=""
[ "$SUBAGENTS" -gt 0 ] && SUB_FMT="${FG_GRAY}S ${NUM_COLOR}${SUBAGENTS}${R}"

BG_FMT=""
[ "$BG_TASKS" -gt 0 ] && BG_FMT="${FG_GRAY}T ${NUM_COLOR}${BG_TASKS}${R}"

# ─── Separators ──────────────────────────────────────────────────────────────
DOT=" "

# ─── Output ──────────────────────────────────────────────────────────────────
LINE1=$(join_with "$SEP" "$CWD_SEG" "$GIT_SEG")
LINE1_NARROW=$(join_with "$SEP" "$CWD_SEG_SHORT" "$GIT_SEG")
LINE2=$(join_with "$DOT" "$CTX" "$TOK_FMT" "$ART_FMT" "$SUB_FMT" "$BG_FMT" "$SB" "$TPS_FMT")
LINE2_NARROW=$(join_with "$DOT" "$CTX" "$TOK_FMT" "$BG_FMT" "$TPS_FMT")

RIGHT_MARGIN="${STATUSLINE_RIGHT_MARGIN:-0}"
[[ "$RIGHT_MARGIN" =~ ^[0-9]+$ ]] || RIGHT_MARGIN=0
TARGET_WIDTH=$((COLS - RIGHT_MARGIN))
[ "$TARGET_WIDTH" -lt 20 ] && TARGET_WIDTH=20

if [ -n "$LINE1" ]; then
  SINGLE_LEFT="${LINE1} ${LINE2}"
else
  SINGLE_LEFT="${LINE2}"
fi

SINGLE_LEFT_LEN=$(visible_len "$SINGLE_LEFT")
RIGHT_LEN=$(visible_len "$RIGHT_SEG")
SINGLE_NEEDED=$SINGLE_LEFT_LEN
[ "$RIGHT_LEN" -gt 0 ] && SINGLE_NEEDED=$((SINGLE_LEFT_LEN + RIGHT_LEN + 1))

if [ "$COLS" -ge 80 ] && [ "$SINGLE_NEEDED" -le "$TARGET_WIDTH" ]; then
  # Single line with mode + model right-aligned at the far right
  printf '%s\n' "$(align_line "$SINGLE_LEFT" "$RIGHT_SEG" "$TARGET_WIDTH" " ")"
elif [ "$COLS" -ge 80 ]; then
  # Medium: two-line layout with border, mode + model right-aligned on top line
  if [ -n "$LINE1" ]; then
    printf '%s\n' "$(align_line "${FG_GRAY}╭─${R} ${LINE1}" "$RIGHT_SEG" "$TARGET_WIDTH" "$SEP")"
    printf '%s\n' "${FG_GRAY}╰─${R} ${LINE2}"
  else
    printf '%s\n' "$(align_line "${LINE2}" "$RIGHT_SEG" "$TARGET_WIDTH" " ")"
  fi
else
  # Narrow: compact two-line, mode + model right-aligned on top line
  if [ -n "$LINE1_NARROW" ] || [ -n "$RIGHT_SEG" ]; then
    printf '%s\n' "$(align_line "$LINE1_NARROW" "$RIGHT_SEG" "$TARGET_WIDTH" "$SEP")"
  fi
  printf '%s\n' "${LINE2_NARROW}"
fi
