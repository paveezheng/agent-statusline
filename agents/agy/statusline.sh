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

stream_small_files_with_rs() {
  local f content
  for f in "$@"; do
    [ -r "$f" ] || continue
    if { content=$(< "$f"); } 2>/dev/null; then
      printf '\036%s\n%s\n' "$f" "$content"
    fi
  done
}

stream_files_with_rs() {
  local f
  for f in "$@"; do
    printf '\036%s\n' "$f"
    cat "$f" 2>/dev/null || true
    printf '\n'
  done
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
TRANSCRIPT_PATH=""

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
      (if (.terminal_width // 0) > 0 then .terminal_width else 0 end),
      (.transcript_path // "")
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
      IFS= read -r TRANSCRIPT_PATH || true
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

# ─── Session Cumulative Tokens (transcript.jsonl across swarm & subagents) ───
STATE_DIR="${STATUSLINE_STATE_DIR:-${XDG_RUNTIME_DIR:-/tmp}/agent-statusline-${UID:-$(id -u)}}"
STDIN_SESSION_TOKENS="$SESSION_TOKENS"

BRAIN_ROOT=""
TP_EXP=""
if [ -n "$TRANSCRIPT_PATH" ]; then
  TP_EXP="$TRANSCRIPT_PATH"
  if [ -n "${HOME:-}" ] && [[ "$TP_EXP" == "~/"* ]]; then
    TP_EXP="${HOME}/${TP_EXP#"~/"}"
  fi
  if [ -z "$CONV_ID" ] && [[ "$TP_EXP" == */.system_generated/logs/transcript.jsonl ]]; then
    CONV_DIR_FROM_TP="${TP_EXP%/.system_generated/logs/transcript.jsonl}"
    if [[ "$CONV_DIR_FROM_TP" == */* ]]; then
      CONV_ID="${CONV_DIR_FROM_TP##*/}"
    fi
  fi
fi
if [ -n "${STATUSLINE_AGY_BRAIN_DIR:-}" ]; then
  BRAIN_ROOT="$STATUSLINE_AGY_BRAIN_DIR"
elif [ -n "$TP_EXP" ] && [[ "$TP_EXP" == */.system_generated/logs/transcript.jsonl ]]; then
  CONV_DIR_FROM_TP="${TP_EXP%/.system_generated/logs/transcript.jsonl}"
  if [[ "$CONV_DIR_FROM_TP" == */* ]]; then
    BRAIN_ROOT="${CONV_DIR_FROM_TP%/*}"
    [ -z "$BRAIN_ROOT" ] && BRAIN_ROOT="/"
  fi
fi
if [ -z "$BRAIN_ROOT" ] && [ -n "${HOME:-}" ]; then
  BRAIN_ROOT="${HOME}/.gemini/antigravity-cli/brain"
fi
while [ "${#BRAIN_ROOT}" -gt 1 ] && [[ "$BRAIN_ROOT" == */ ]]; do
  BRAIN_ROOT="${BRAIN_ROOT%/}"
done

if command -v jq >/dev/null 2>&1 \
   && [ -n "$CONV_ID" ] && [[ "$CONV_ID" =~ ^[a-zA-Z0-9_-]+$ ]] \
   && [ -n "$BRAIN_ROOT" ] && [ -d "$BRAIN_ROOT" ]; then
  BRAIN_PREFIX="$BRAIN_ROOT"
  [ "$BRAIN_PREFIX" = "/" ] && BRAIN_PREFIX=""

  # Resolve worker -> coordinator root when focused on a swarm worker
  ROOT_CONV_ID="$CONV_ID"
  SELF_MEMBERS="${BRAIN_PREFIX}/${CONV_ID}/.system_generated/swarm/members.json"
  if [ ! -f "$SELF_MEMBERS" ] || [ ! -r "$SELF_MEMBERS" ]; then
    MSG_DIR="${BRAIN_PREFIX}/${CONV_ID}/.system_generated/messages"
    if [ -d "$MSG_DIR" ]; then
      MSG_FILES=()
      for mf in "$MSG_DIR"/*.json; do
        [ -f "$mf" ] && [ -r "$mf" ] || continue
        [ "${mf##*/}" = "read.json" ] && continue
        MSG_FILES+=("$mf")
      done
      if [ "${#MSG_FILES[@]}" -gt 0 ]; then
        CAND_ROOTS=$(
          stream_small_files_with_rs "${MSG_FILES[@]}" | jq -n -R -r '
            reduce inputs as $l ({cur: "", files: {}};
              if ($l | startswith("\u001e")) then
                .cur = ($l | .[1:])
              else
                .files[.cur] = ((.files[.cur] // "") + $l + "\n")
              end
            )
            | .files | to_entries[]
            | (.value | fromjson? // empty)
            | if type == "object" and (.sourceMetadata | type) == "object" then
                (.sourceMetadata.rootConversationId | select(type == "string" and length > 0))
              else empty end
          ' 2>/dev/null || true
        )
        if [ -n "$CAND_ROOTS" ]; then
          while IFS= read -r cand_root; do
            cand_members="${BRAIN_PREFIX}/${cand_root}/.system_generated/swarm/members.json"
            if [[ "$cand_root" =~ ^[a-zA-Z0-9_-]+$ ]] \
               && [ -f "$cand_members" ] && [ -r "$cand_members" ]; then
              ROOT_CONV_ID="$cand_root"
              break
            fi
          done <<< "$CAND_ROOTS"
        fi
      fi
    fi
  fi

  # Deduplicated BFS over swarm/members.json and recursive subagents/*.json
  MAX_CONVS=64
  QUEUE=("$ROOT_CONV_ID")
  VISITED="|${ROOT_CONV_ID}|"
  Q_IDX=0

  while [ "$Q_IDX" -lt "${#QUEUE[@]}" ] && [ "${#QUEUE[@]}" -lt "$MAX_CONVS" ]; do
    cid="${QUEUE[Q_IDX]}"
    Q_IDX=$((Q_IDX + 1))

    META_FILES=()
    mfile="${BRAIN_PREFIX}/${cid}/.system_generated/swarm/members.json"
    [ -f "$mfile" ] && [ -r "$mfile" ] && META_FILES+=("$mfile")

    sdir="${BRAIN_PREFIX}/${cid}/.system_generated/subagents"
    if [ -d "$sdir" ]; then
      for sf in "$sdir"/*.json; do
        [ -f "$sf" ] && [ -r "$sf" ] || continue
        META_FILES+=("$sf")
      done
    fi

    if [ "${#META_FILES[@]}" -gt 0 ]; then
      CHILD_IDS=$(
        stream_small_files_with_rs "${META_FILES[@]}" | jq -n -R -r '
          reduce inputs as $l ({cur: "", files: {}};
            if ($l | startswith("\u001e")) then
              .cur = ($l | .[1:])
            else
              .files[.cur] = ((.files[.cur] // "") + $l + "\n")
            end
          )
          | .files | to_entries[]
          | (.value | fromjson? // empty)
          | if type == "object" then
              (if (.members | type) == "object" then
                (.members[]? | if type == "object" then (.conversation_id | select(type == "string" and length > 0)) else empty end)
              else empty end),
              (.conversationId | select(type == "string" and length > 0))
            else empty end
        ' 2>/dev/null || true
      )
      if [ -n "$CHILD_IDS" ]; then
        while IFS= read -r child_id; do
          [ -n "$child_id" ] || continue
          [[ "$child_id" =~ ^[a-zA-Z0-9_-]+$ ]] || continue
          if [[ "$VISITED" != *"|${child_id}|"* ]]; then
            VISITED="${VISITED}${child_id}|"
            QUEUE+=("$child_id")
            [ "${#QUEUE[@]}" -ge "$MAX_CONVS" ] && break
          fi
        done <<< "$CHILD_IDS"
      fi
    fi
  done

  if [[ "$VISITED" != *"|${CONV_ID}|"* ]] && [ "${#QUEUE[@]}" -lt "$MAX_CONVS" ]; then
    VISITED="${VISITED}${CONV_ID}|"
    QUEUE+=("$CONV_ID")
  fi

  ROOT_TRANSCRIPT="${BRAIN_PREFIX}/${ROOT_CONV_ID}/.system_generated/logs/transcript.jsonl"

  T_CIDS=()
  T_FILES=()
  T_IS_ROOT=()
  for cid in "${QUEUE[@]}"; do
    tfile="${BRAIN_PREFIX}/${cid}/.system_generated/logs/transcript.jsonl"
    if [ -f "$tfile" ] && [ -r "$tfile" ] && [ -s "$tfile" ]; then
      T_CIDS+=("$cid")
      T_FILES+=("$tfile")
      if [ "$cid" = "$ROOT_CONV_ID" ]; then
        T_IS_ROOT+=(1)
      else
        T_IS_ROOT+=(0)
      fi
    fi
  done

  if [ "${#T_FILES[@]}" -gt 0 ]; then
    T_INO=()
    T_SIZE=()
    T_MTIME=()
    for ((i = 0; i < ${#T_FILES[@]}; i++)); do
      T_INO+=("")
      T_SIZE+=("")
      T_MTIME+=("")
    done

    STAT_OUT=$(stat -c $'%i\t%s\t%Y\t%n' "${T_FILES[@]}" 2>/dev/null || true)
    if [ -z "$STAT_OUT" ]; then
      STAT_OUT=$(stat -f $'%i\t%z\t%m\t%N' "${T_FILES[@]}" 2>/dev/null || true)
    fi
    if [ -n "$STAT_OUT" ]; then
      while IFS=$'\t' read -r s_ino s_size s_mtime s_path; do
        [[ "$s_ino" =~ ^[0-9]+$ ]] && [[ "$s_size" =~ ^[0-9]+$ ]] && [[ "$s_mtime" =~ ^[0-9]+$ ]] || continue
        for ((i = 0; i < ${#T_FILES[@]}; i++)); do
          if [ "${T_FILES[i]}" = "$s_path" ]; then
            T_INO[i]="$s_ino"
            T_SIZE[i]="$s_size"
            T_MTIME[i]="$s_mtime"
            break
          fi
        done
      done <<< "$STAT_OUT"
    fi

    T_HAS_PREV=()
    T_PREV_IN=()
    T_PREV_CACHE=()
    T_PREV_OUT=()
    T_PREV_RAW_OUT=()
    T_IN=()
    T_CACHE=()
    T_OUT=()
    T_RAW_OUT=()
    T_VALID=()
    DIRTY_INDICES=()
    DIRTY_FILES=()

    for ((i = 0; i < ${#T_FILES[@]}; i++)); do
      cid="${T_CIDS[i]}"
      is_root="${T_IS_ROOT[i]}"
      cfile="${STATE_DIR}/agy_ctok_${cid}.state"

      has_prev=0
      c_ino="" c_size="" c_mtime="" c_is_root="" c_in=0 c_cache=0 c_out=0 c_raw=0
      if [ -f "$cfile" ] && [ -r "$cfile" ]; then
        if read -r c_ino c_size c_mtime c_is_root c_in c_cache c_out c_raw < "$cfile" 2>/dev/null; then
          if [[ "$c_ino" =~ ^[0-9]+$ ]] && [[ "$c_size" =~ ^[0-9]+$ ]] && [[ "$c_mtime" =~ ^[0-9]+$ ]] \
             && [ "$c_is_root" = "$is_root" ] && [[ "$c_in" =~ ^[0-9]+$ ]] && [[ "$c_cache" =~ ^[0-9]+$ ]] \
             && [[ "$c_out" =~ ^[0-9]+$ ]] && [[ "$c_raw" =~ ^[0-9]+$ ]]; then
            has_prev=1
          fi
        fi
      fi
      if [ "$has_prev" -eq 0 ]; then
        c_in=0 c_cache=0 c_out=0 c_raw=0
      fi

      T_HAS_PREV+=("$has_prev")
      T_PREV_IN+=("$c_in")
      T_PREV_CACHE+=("$c_cache")
      T_PREV_OUT+=("$c_out")
      T_PREV_RAW_OUT+=("$c_raw")

      if [ "$has_prev" -eq 1 ] && [ -n "${T_INO[i]}" ] \
         && [ "$c_ino" = "${T_INO[i]}" ] && [ "$c_size" = "${T_SIZE[i]}" ] \
         && [ "$c_mtime" = "${T_MTIME[i]}" ]; then
        T_IN+=("$c_in")
        T_CACHE+=("$c_cache")
        T_OUT+=("$c_out")
        T_RAW_OUT+=("$c_raw")
        T_VALID+=(1)
      else
        T_IN+=("$c_in")
        T_CACHE+=("$c_cache")
        T_OUT+=("$c_out")
        T_RAW_OUT+=("$c_raw")
        T_VALID+=(0)
        DIRTY_INDICES+=("$i")
        DIRTY_FILES+=("${T_FILES[i]}")
      fi
    done

    if [ "${#DIRTY_FILES[@]}" -gt 0 ]; then
      JQ_TOK_OUT=$(
        stream_files_with_rs "${DIRTY_FILES[@]}" | jq -n -R -r --arg root_file "$ROOT_TRANSCRIPT" '
          reduce inputs as $line (
            {cur: "", files: {}};
            if ($line | startswith("\u001e")) then
              .cur = ($line | .[1:])
            elif ($line == "" or $line == "\r") then .
            else
              .cur as $fn
              | ($line | fromjson? // null) as $o
              | if $o == null then
                  if ($line | explode | all(. == 32 or . == 9 or . == 13 or . == 10)) then .
                  else .files[$fn].bad = true
                  end
                elif ($o | type) != "object" then
                  .files[$fn].bad = true
                elif ($fn != $root_file)
                     and ($o.type == "SYSTEM_MESSAGE")
                     and (($o.content | type) == "string")
                     and ($o.content | contains("Everything before this turn is @")) then
                  .files[$fn] = {
                    in: 0,
                    cache: 0,
                    out: 0,
                    raw_out: (.files[$fn].raw_out // 0),
                    bad: (.files[$fn].bad // false)
                  }
                else
                  (if ($o.input_tokens | type) == "number" and $o.input_tokens > 0 then $o.input_tokens else 0 end) as $it
                  | (if ($o.cache_read_tokens | type) == "number" and $o.cache_read_tokens > 0 then $o.cache_read_tokens else 0 end) as $ct
                  | (if ($o.output_tokens | type) == "number" and $o.output_tokens > 0 then $o.output_tokens else 0 end) as $ot
                  | .files[$fn].in      = ((.files[$fn].in      // 0) + $it)
                  | .files[$fn].cache   = ((.files[$fn].cache   // 0) + $ct)
                  | .files[$fn].out     = ((.files[$fn].out     // 0) + $ot)
                  | .files[$fn].raw_out = ((.files[$fn].raw_out // 0) + $ot)
                  | .files[$fn].bad     = (.files[$fn].bad      // false)
                end
            end
          )
          | .files | to_entries[]
          | "\((.value.in // 0) | floor)\t\((.value.cache // 0) | floor)\t\((.value.out // 0) | floor)\t\((.value.raw_out // 0) | floor)\t\(if .value.bad then 1 else 0 end)\t\(.key)"
        ' 2>/dev/null || true
      )

      CACHE_DIR_READY=0
      if [ -n "$JQ_TOK_OUT" ]; then
        while IFS=$'\t' read -r f_in f_cache f_out f_raw f_bad f_path; do
          [[ "$f_in" =~ ^[0-9]+$ ]] || f_in=0
          [[ "$f_cache" =~ ^[0-9]+$ ]] || f_cache=0
          [[ "$f_out" =~ ^[0-9]+$ ]] || f_out=0
          [[ "$f_raw" =~ ^[0-9]+$ ]] || f_raw=0
          [[ "$f_bad" =~ ^[01]$ ]] || f_bad=1

          match_idx=-1
          for idx in "${DIRTY_INDICES[@]}"; do
            if [ "${T_FILES[idx]}" = "$f_path" ]; then
              match_idx="$idx"
              break
            fi
          done
          [ "$match_idx" -ge 0 ] || continue

          if [ "$f_bad" -eq 1 ]; then
            if [ "${T_HAS_PREV[match_idx]}" -eq 1 ]; then
              T_IN[match_idx]="${T_PREV_IN[match_idx]}"
              T_CACHE[match_idx]="${T_PREV_CACHE[match_idx]}"
              T_OUT[match_idx]="${T_PREV_OUT[match_idx]}"
              T_RAW_OUT[match_idx]="${T_PREV_RAW_OUT[match_idx]}"
            else
              T_IN[match_idx]="$f_in"
              T_CACHE[match_idx]="$f_cache"
              T_OUT[match_idx]="$f_out"
              T_RAW_OUT[match_idx]="$f_raw"
            fi
            T_VALID[match_idx]=0
          else
            T_IN[match_idx]="$f_in"
            T_CACHE[match_idx]="$f_cache"
            T_OUT[match_idx]="$f_out"
            T_RAW_OUT[match_idx]="$f_raw"
            T_VALID[match_idx]=1

            if [ -n "${T_INO[match_idx]}" ]; then
              if [ "$CACHE_DIR_READY" -eq 0 ]; then
                if mkdir -p "$STATE_DIR" 2>/dev/null; then
                  chmod 700 "$STATE_DIR" 2>/dev/null || true
                  if [ -d "$STATE_DIR" ] && [ -w "$STATE_DIR" ]; then
                    CACHE_DIR_READY=1
                  else
                    CACHE_DIR_READY=-1
                  fi
                else
                  CACHE_DIR_READY=-1
                fi
              fi
              if [ "$CACHE_DIR_READY" -eq 1 ]; then
                cfile="${STATE_DIR}/agy_ctok_${T_CIDS[match_idx]}.state"
                tmp_cfile="${cfile}.tmp.$$"
                if { printf '%s %s %s %s %d %d %d %d\n' \
                  "${T_INO[match_idx]}" "${T_SIZE[match_idx]}" "${T_MTIME[match_idx]}" "${T_IS_ROOT[match_idx]}" \
                  "$f_in" "$f_cache" "$f_out" "$f_raw" \
                  > "$tmp_cfile"; } 2>/dev/null; then
                  mv -f "$tmp_cfile" "$cfile" 2>/dev/null || rm -f "$tmp_cfile" 2>/dev/null || true
                fi
              fi
            fi
          fi
        done <<< "$JQ_TOK_OUT"
      fi
    fi

    TOTAL_IN=0
    TOTAL_CACHE=0
    TOTAL_OUT=0
    FOCUSED_RAW_OUT=0
    HAS_FOCUSED_STATS=0
    for ((i = 0; i < ${#T_FILES[@]}; i++)); do
      TOTAL_IN=$((TOTAL_IN + T_IN[i]))
      TOTAL_CACHE=$((TOTAL_CACHE + T_CACHE[i]))
      TOTAL_OUT=$((TOTAL_OUT + T_OUT[i]))
      if [ "${T_CIDS[i]}" = "$CONV_ID" ] && [ "${T_VALID[i]}" -eq 1 ]; then
        FOCUSED_RAW_OUT="${T_RAW_OUT[i]}"
        HAS_FOCUSED_STATS=1
      fi
    done

    case "${STATUSLINE_TOKEN_MODE:-total}" in
      nocache)
        TRANSCRIPT_TOKENS=$((TOTAL_IN + TOTAL_OUT))
        ;;
      *)
        TRANSCRIPT_TOKENS=$((TOTAL_IN + TOTAL_CACHE + TOTAL_OUT))
        ;;
    esac

    IN_FLIGHT_OUT=0
    if [ "$HAS_FOCUSED_STATS" -eq 1 ] && [ "$OUT_TOKENS" -gt "$FOCUSED_RAW_OUT" ]; then
      IN_FLIGHT_OUT=$((OUT_TOKENS - FOCUSED_RAW_OUT))
    fi

    if [ "$TRANSCRIPT_TOKENS" -gt 0 ]; then
      SESSION_TOKENS=$((TRANSCRIPT_TOKENS + IN_FLIGHT_OUT))
    else
      SESSION_TOKENS="$STDIN_SESSION_TOKENS"
    fi
  fi
fi

# ─── TPS State Machine (tracks working/thinking duration only) ───────────────
LAST_TPS_X10=0
if [ -n "$CONV_ID" ]; then
  NOW_MS=$(now_ms)
  SAFE_CONV_ID="${CONV_ID//[^a-zA-Z0-9_-]/_}"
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

  if mkdir -p "$STATE_DIR" 2>/dev/null; then
    chmod 700 "$STATE_DIR" 2>/dev/null || true
    TMP_STATE="${STATE_FILE}.tmp.$$"
    if { printf '%s %d %d %d %d %d %d %d %d\n' \
      "${AGENT_STATE:-idle}" "$WORK_START_MS" "$WORK_START_TOK" "$WORK_END_MS" \
      "$FIRST_TOK_MS" "$FIRST_TOK_VAL" "$LAST_TOK_MS" "$OUT_TOKENS" "$LAST_TPS_X10" \
      > "$TMP_STATE"; } 2>/dev/null; then
      mv -f "$TMP_STATE" "$STATE_FILE" 2>/dev/null || rm -f "$TMP_STATE" 2>/dev/null || true
    fi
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
