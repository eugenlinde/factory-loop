#!/usr/bin/env bash
set -uo pipefail

case $0 in
  */*) HERE=${0%/*} ;;
  *) HERE=. ;;
esac
HERE=$(cd "$HERE" && pwd)
BIN=${LOOP_BIN:-${HERE%/*}/bin}
. "$BIN/lib.sh"
loop_claude_token || exit 2
. "$BIN/count.sh"

PO_DIR=${PO_DIR:-/po}
STATE=${STATE:-/state}
LOGS=${LOGS:-/logs}
JOURNAL=${JOURNAL:-/po/journal}
export STATE LOGS JOURNAL

MODEL=claude-sonnet-5-5
WEEK=604800
BUILD_LIMIT=40
CRASH_LIMIT=10
LIMIT_SLEEP_MIN=60
LIMIT_SLEEP_MAX=18000
LIMIT_SLEEP_DEFAULT=900
RETRY_SLEEP=60
CRASH_SLEEP_MAX=1800
UUID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
NUDGE_INTERRUPTED="You were interrupted. Re-read ROADMAP.md and the open decisions file, then continue."
NUDGE_LIMIT="The usage limit has reset. Continue."
NUDGE_NO_DONE="You ended your turn without calling po-done. The loop is not finished: re-read ROADMAP.md and continue."
STAMP=". as \$line | (try fromjson catch null) | (if type == \"object\" then . else {raw: \$line} end) + {loop_at: (now | todate)}"
PATH_PATTERN='^/[A-Za-z0-9_./-]*$'

for name in PO_DIR STATE LOGS JOURNAL; do
  [[ ${!name} =~ $PATH_PATTERN ]] || {
    echo "run: $name is not an absolute path" >&2
    exit 2
  }
done

[ -f "$PO_DIR/START.md" ] || {
  echo "run: $PO_DIR/START.md not found" >&2
  exit 2
}

[[ ${LOOP_NOW:-0} =~ ^[0-9]{1,15}$ ]] || {
  echo "run: LOOP_NOW is not an integer" >&2
  exit 2
}

SLEEPER=$(loop_command LOOP_SLEEP sleep) || exit 2

mkdir -p "$STATE" "$LOGS"
stream=$LOGS/po-stream.jsonl

now() {
  if [ -n "${LOOP_NOW:-}" ]; then
    printf '%s\n' "$LOOP_NOW"
  else
    date +%s
  fi
}

write_atomic() {
  printf '%s\n' "$2" > "$1.tmp"
  mv "$1.tmp" "$1"
}

nap() {
  "$SLEEPER" "$1"
}

new_uuid() {
  local id
  if [ -r /proc/sys/kernel/random/uuid ]; then
    id=$(cat /proc/sys/kernel/random/uuid)
  else
    id=$(uuidgen)
  fi
  printf '%s\n' "$id" | tr 'A-F' 'a-f'
}

stop() {
  local code=$1 reason=$2 extra
  extra=$(jq -cn --argjson exit "$code" '{exit: $exit}')
  loop_event run "$reason" "$extra"
  exit "$code"
}

limit_reset() {
  local offset=$1
  tail -c +$((offset + 1)) "$stream" | jq -nrR '
    [inputs | fromjson? | select(type == "object")] as $events
    | ([$events[] | select(.type == "rate_limit_event" and .rate_limit_info.status == "rejected")] | last) as $rejected
    | ([$events[] | select(.type == "result" and .api_error_status == 429)] | last) as $throttled
    | if $rejected != null then ($rejected.rate_limit_info.resetsAt | if type == "number" and . >= 0 then floor | tostring else "unknown" end)
      elif $throttled != null then "unknown"
      else "none" end' 2> /dev/null
}

session_seen() {
  local seen
  [ -f "$stream" ] || return 1
  seen=$(jq -nrR --arg id "$session" '
    [inputs | fromjson? | select(type == "object" and .session_id == $id)] | length > 0' "$stream" 2> /dev/null) || return 1
  [ "$seen" = true ]
}

mark_started_if_seen() {
  if [ ! -e "$STATE/session-started" ] && session_seen; then
    write_atomic "$STATE/session-started" "$session"
  fi
}

count_into() {
  local value
  value=$("$2") && [[ $value =~ ^[0-9]{1,9}$ ]] || {
    loop_event run error '{"why":"count"}'
    exit 1
  }
  printf -v "$1" '%s' "$value"
}

limit_sleep() {
  local reset=$1 seconds=$LIMIT_SLEEP_DEFAULT
  if [[ $reset =~ ^[0-9]{1,15}$ ]]; then
    seconds=$((reset - $(now) + 60))
    [ "$seconds" -ge "$LIMIT_SLEEP_MIN" ] || seconds=$LIMIT_SLEEP_MIN
    [ "$seconds" -le "$LIMIT_SLEEP_MAX" ] || seconds=$LIMIT_SLEEP_MAX
  fi
  printf '%s\n' "$seconds"
}

if [ -e "$STATE/session-id" ]; then
  session=$(head -n 1 "$STATE/session-id")
  [[ $session =~ $UUID_PATTERN ]] || {
    echo "run: $STATE/session-id is not a lowercase uuid" >&2
    exit 2
  }
else
  session=$(new_uuid)
  [[ $session =~ $UUID_PATTERN ]] || {
    echo "run: could not make a session id" >&2
    exit 2
  }
  write_atomic "$STATE/session-id" "$session"
fi

if [ -e "$STATE/started-at" ]; then
  started=$(head -n 1 "$STATE/started-at")
  [[ $started =~ ^[0-9]{1,15}$ ]] || {
    echo "run: $STATE/started-at is not epoch seconds" >&2
    exit 2
  }
else
  started=$(now)
  write_atomic "$STATE/started-at" "$started"
fi

start_prompt=$(cat "$PO_DIR/START.md")
prompt=$NUDGE_INTERRUPTED
crashes=0
crash_sleep=$RETRY_SLEEP

while true; do
  [ ! -e "$STATE/done" ] || stop 0 'done'
  [ $(($(now) - started)) -lt $WEEK ] || stop 1 days
  total=""
  open=""
  count_into total count_total
  count_into open count_open
  if [ "$total" -ge $BUILD_LIMIT ] && [ "$open" -eq 0 ]; then
    stop 1 budget
  fi

  mark_started_if_seen

  offset=0
  [ ! -f "$stream" ] || offset=$(wc -c < "$stream" | tr -d ' ')

  if [ -e "$STATE/session-started" ]; then
    session_flag=--resume
    call_prompt=$prompt
  else
    session_flag=--session-id
    call_prompt=$start_prompt
  fi
  left=$((started + WEEK - $(now)))
  (cd "$PO_DIR" && CLAUDE_CODE_OAUTH_TOKEN="${CLAUDE_CODE_OAUTH_TOKEN-}" timeout "$left" claude -p "$call_prompt" "$session_flag" "$session" --model "$MODEL" --permission-mode dontAsk --output-format stream-json --verbose) \
    2>> "$LOGS/po-stderr.log" | jq -cR --unbuffered "$STAMP" >> "$stream"
  statuses=("${PIPESTATUS[@]}")
  code=${statuses[0]}
  [ "${statuses[1]}" -eq 0 ] || echo "run: stamping the stream failed with exit ${statuses[1]}" >> "$LOGS/po-stderr.log"

  [ ! -e "$STATE/done" ] || continue
  [ "$code" -ne 124 ] || stop 1 days

  reset=none
  if ! reset=$(limit_reset "$offset") || [[ ! $reset =~ ^(none|unknown|[0-9]{1,15})$ ]]; then
    reset=none
    [ "$code" -ne 0 ] || code=1
  fi
  if [ "$reset" != none ]; then
    crashes=0
    crash_sleep=$RETRY_SLEEP
    seconds=$(limit_sleep "$reset")
    extra=$(jq -cn --argjson sleep "$seconds" '{sleep: $sleep}')
    loop_event run limit "$extra"
    nap "$seconds"
    prompt=$NUDGE_LIMIT
  elif [ "$code" -ne 0 ]; then
    crashes=$((crashes + 1))
    [ "$crashes" -lt $CRASH_LIMIT ] || stop 1 crashes
    nap "$crash_sleep"
    crash_sleep=$((crash_sleep * 2))
    [ "$crash_sleep" -le $CRASH_SLEEP_MAX ] || crash_sleep=$CRASH_SLEEP_MAX
    prompt=$NUDGE_INTERRUPTED
  else
    crashes=0
    crash_sleep=$RETRY_SLEEP
    nap $RETRY_SLEEP
    prompt=$NUDGE_NO_DONE
  fi
done
