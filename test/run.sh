#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

UUID=123e4567-e89b-42d3-a456-426614174000
LIMIT_REJECTED='{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":RESET,"rateLimitType":"five_hour"}}'
LIMIT_ALLOWED='{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1796931000,"rateLimitType":"five_hour"}}'
RESULT_429='{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"limit"}'
INIT='{"type":"system","subtype":"init","session_id":"SESSION_ID"}'
RESULT_OK='{"type":"result","subtype":"success","is_error":false,"api_error_status":null,"result":"ok"}'

setup() {
  begin "$1"
  export STATE="$CASE_DIR/state" LOGS="$CASE_DIR/logs" PO_DIR="$CASE_DIR/po"
  export STUB_CLAUDE_DIR="$CASE_DIR/claude"
  export CLAUDE_CODE_OAUTH_TOKEN=tok-claude-secret
  export LOOP_NOW=1000000
  unset LOOP_SLEEP STUB_TIMEOUT_EXPIRE_ON
  export LOOP_SLEEP=echo
  mkdir -p "$STATE" "$LOGS" "$PO_DIR" "$STUB_CLAUDE_DIR"
  echo "Start the work." > "$PO_DIR/START.md"
  echo $((LOOP_NOW - 100)) > "$STATE/started-at"
}

script() {
  local n=$1 out=$2 code=${3:-0}
  printf '%s\n' "$out" > "$STUB_CLAUDE_DIR/$n.out"
  echo "$code" > "$STUB_CLAUDE_DIR/$n.exit"
}

script_exit() {
  echo "$2" > "$STUB_CLAUDE_DIR/$1.exit"
}

script_done() {
  : > "$STUB_CLAUDE_DIR/$1.done"
}

wrapper() {
  OUTPUT=$(env PATH="$HERE/stubs:$PATH" bash "$ROOT/po/run.sh" 2>&1)
  STATUS=$?
}

claude_calls() {
  grep -c '^claude ' "$STUB_LOG"
}

expect_calls() {
  local calls
  calls=$(claude_calls)
  if [ "$calls" -ne "$1" ]; then fail "claude called $calls times, expected $1"; fi
}

limit_line() {
  printf '%s\n' "${LIMIT_REJECTED/RESET/$1}"
}

echo "run.sh"

setup "the first call sets the session id, later calls resume it, done stops with 0"
script 1 "$INIT" 0
script_done 2
wrapper
expect_status 0
expect_calls 2
id=$(cat "$STATE/session-id")
[[ $id =~ ^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$ ]] || fail "session id is not a lowercase uuid: $id"
first=$(grep '^claude ' "$STUB_LOG" | sed -n 1p)
second=$(grep '^claude ' "$STUB_LOG" | sed -n 2p)
expect_output 60
[ "$first" = "claude -p Start the work. --session-id $id --model claude-sonnet-5-5 --permission-mode dontAsk --output-format stream-json --verbose" ] || fail "first call: $first"
[ "$second" = "claude -p You ended your turn without calling po-done. The loop is not finished: re-read ROADMAP.md and continue. --resume $id --model claude-sonnet-5-5 --permission-mode dontAsk --output-format stream-json --verbose" ] || fail "second call: $second"
if ! grep -q "^cwd .*/po$" "$STUB_LOG"; then fail "claude did not run in PO_DIR"; fi
grep -qF '"subtype":"init"' "$LOGS/po-stream.jsonl" || fail "the stream was not appended to the log"
expect_event '.tool == "run" and .result == "done"'
end

setup "a first call that crashes without an init line starts the session again"
script 1 "" 1
script 2 "$INIT" 1
script_done 4
wrapper
expect_status 0
second=$(grep '^claude ' "$STUB_LOG" | sed -n 2p)
third=$(grep '^claude ' "$STUB_LOG" | sed -n 3p)
case $second in "claude -p Start the work. --session-id "*) ;; *) fail "second call: $second" ;; esac
case $third in "claude -p You were interrupted."*" --resume "*) ;; *) fail "third call: $third" ;; esac
end

setup "a first call that hits the limit without an init line starts the session again"
script 1 "$(limit_line $((LOOP_NOW + 100)))" 1
script_done 2
wrapper
expect_output 160
second=$(grep '^claude ' "$STUB_LOG" | sed -n 2p)
case $second in "claude -p Start the work. --session-id "*) ;; *) fail "second call: $second" ;; esac
[ ! -e "$STATE/session-started" ] || fail "marked started without an init line"
end

setup "an init line followed by a crash resumes"
script 1 "$INIT" 1
script_done 2
wrapper
[ -e "$STATE/session-started" ] || fail "session-started not written"
second=$(grep '^claude ' "$STUB_LOG" | sed -n 2p)
case $second in "claude -p You were interrupted."*" --resume "*) ;; *) fail "second call: $second" ;; esac
end

setup "an init line of another session does not count"
script 1 '{"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-000000000000"}' 1
script_done 2
wrapper
[ ! -e "$STATE/session-started" ] || fail "session-started written for a foreign id"
end

setup "an init line of the stored session from an earlier run counts: resume"
echo "$UUID" > "$STATE/session-id"
rm -f "$STATE/session-started"
printf '%s\n' "${INIT/SESSION_ID/$UUID}" > "$LOGS/po-stream.jsonl"
script_done 1
wrapper
first=$(grep '^claude ' "$STUB_LOG" | sed -n 1p)
case $first in *" --resume $UUID "*) ;; *) fail "first call: $first" ;; esac
[ -e "$STATE/session-started" ] || fail "session-started not written"
end

setup "a wrapper killed during the first call resumes after the restart"
script 1 "$INIT" 137
script_done 2
wrapper
: > "$STUB_LOG"
rm -f "$STATE/done" "$STATE/session-started"
echo 2 > "$STUB_CLAUDE_DIR/count"
script_done 3
wrapper
expect_status 0
first=$(grep '^claude ' "$STUB_LOG" | sed -n 1p)
case $first in *" --resume $(cat "$STATE/session-id") "*) ;; *) fail "restart call: $first" ;; esac
end

setup "a stream line gets a loop_at timestamp and keeps its fields"
script 1 "$INIT" 0
script_done 2
wrapper
line=$(sed -n 1p "$LOGS/po-stream.jsonl")
jq -e '.type == "system" and .subtype == "init" and (.loop_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))' <<< "$line" > /dev/null || fail "no loop_at on the stream line: $line"
end

setup "a line that is not JSON is kept as raw with a timestamp"
script 1 "plain text from claude" 0
script_done 2
wrapper
line=$(sed -n 1p "$LOGS/po-stream.jsonl")
jq -e '.raw == "plain text from claude" and has("loop_at")' <<< "$line" > /dev/null || fail "raw line not kept: $line"
end

setup "the exit status of claude, not of jq, decides a crash"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$INIT" 3
script_done 2
wrapper
expect_status 0
expect_output 60
grep -qF "You were interrupted." "$STUB_LOG" || fail "crash nudge missing"
end

setup "a failing timestamp filter is noted in the stderr log"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
mkdir "$CASE_DIR/bin"
real_jq=$(command -v jq)
cat > "$CASE_DIR/bin/jq" <<WRAP
#!/usr/bin/env bash
if [ "\${1:-}" = -cR ]; then cat > /dev/null; exit 6; fi
exec $real_jq "\$@"
WRAP
chmod +x "$CASE_DIR/bin/jq"
script 1 "$INIT" 0
script_done 2
OUTPUT=$(env PATH="$CASE_DIR/bin:$HERE/stubs:$PATH" bash "$ROOT/po/run.sh" 2>&1)
STATUS=$?
grep -qF "stamping the stream failed with exit 6" "$LOGS/po-stderr.log" || fail "no note in po-stderr.log"
end

setup "a malformed events line stops the budget check with 1 and an error event"
echo "$UUID" > "$STATE/session-id"
echo "not json" > "$JOURNAL/events.jsonl"
wrapper
expect_status 1
expect_calls 0
grep -q '"tool":"run","result":"error","seconds":[0-9]*,"why":"count"' "$JOURNAL/events.jsonl" || fail "no count error event"
end

setup "a jq failure reading the stream is a crash, not a limit"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
mkdir "$CASE_DIR/bin"
real_jq=$(command -v jq)
cat > "$CASE_DIR/bin/jq" <<WRAP
#!/usr/bin/env bash
if [ "\${1:-}" = -nrR ] && [ "\$#" -eq 2 ]; then exit 5; fi
exec $real_jq "\$@"
WRAP
chmod +x "$CASE_DIR/bin/jq"
script 1 "$(limit_line $((LOOP_NOW + 500)))" 0
script_done 2
OUTPUT=$(env PATH="$CASE_DIR/bin:$HERE/stubs:$PATH" bash "$ROOT/po/run.sh" 2>&1)
STATUS=$?
expect_output 60
if [ -e "$JOURNAL/events.jsonl" ] && grep -q '"result":"limit"' "$JOURNAL/events.jsonl"; then fail "treated as a limit"; fi
grep -qF "You were interrupted." "$STUB_LOG" || fail "crash nudge missing"
end

setup "a malformed LOOP_NOW stops with 2"
LOOP_NOW=soon wrapper
expect_status 2
expect_calls 0
end

setup "session-id and started-at are written without leftovers"
rm "$STATE/started-at"
script_done 1
wrapper
for leftover in "$STATE"/*.tmp; do
  [ ! -e "$leftover" ] || fail "temp file left: $leftover"
done
end


setup "a restart after the session started resumes"
script 1 "$INIT" 0
script_done 2
wrapper
: > "$STUB_LOG"
rm "$STATE/done"
echo 2 > "$STUB_CLAUDE_DIR/count"
script_done 3
wrapper
expect_status 0
first=$(grep '^claude ' "$STUB_LOG" | sed -n 1p)
case $first in *" --resume $(cat "$STATE/session-id") "*) ;; *) fail "restart call: $first" ;; esac
end

setup "an existing session id is resumed, never recreated"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script_done 1
wrapper
expect_status 0
grep -q -- "--resume $UUID" "$STUB_LOG" || fail "did not resume the stored session"
if grep -q -- "--session-id" "$STUB_LOG"; then fail "started a new session"; fi
end

setup "done at the start stops with 0 without a call"
touch "$STATE/done"
wrapper
expect_status 0
expect_calls 0
expect_event '.tool == "run" and .result == "done"'
end

setup "a bad session id stops with 2"
echo "NOT-A-UUID" > "$STATE/session-id"
wrapper
expect_status 2
expect_calls 0
end

setup "an uppercase session id is refused"
echo "${UUID/e4567/E4567}" > "$STATE/session-id"
wrapper
expect_status 2
end

setup "a malformed path in the environment stops with 2"
STATE=relative/state wrapper
expect_status 2
expect_calls 0
end

setup "a missing START.md stops with 2"
rm "$PO_DIR/START.md"
wrapper
expect_status 2
expect_calls 0
end

setup "a rejected rate limit sleeps until resetsAt plus 60 and nudges"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$(limit_line $((LOOP_NOW + 500)))" 1
script_done 2
wrapper
expect_status 0
expect_output 560
grep -qF "claude -p The usage limit has reset. Continue. --resume $UUID" "$STUB_LOG" || fail "limit nudge missing"
expect_event '.tool == "run" and .result == "limit" and .sleep == 560'
end

setup "a limit with a zero exit is still a limit"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$(limit_line $((LOOP_NOW + 100)))" 0
script_done 2
wrapper
expect_output 160
end

setup "a 429 result without resetsAt sleeps 900"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$RESULT_429" 1
script_done 2
wrapper
expect_output 900
grep -qF "The usage limit has reset. Continue." "$STUB_LOG" || fail "limit nudge missing"
expect_event '.tool == "run" and .result == "limit" and .sleep == 900'
end

setup "a rejected event whose resetsAt is not a number sleeps 900"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":"soon"}}' 1
script_done 2
wrapper
expect_output 900
end

setup "a reset in the past sleeps at least 60"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$(limit_line $((LOOP_NOW - 5000)))" 1
script_done 2
wrapper
expect_output 60
expect_event '.tool == "run" and .result == "limit" and .sleep == 60'
end

setup "a reset far away sleeps at most 18000"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$(limit_line $((LOOP_NOW + 90000)))" 1
script_done 2
wrapper
expect_event '.tool == "run" and .result == "limit" and .sleep == 18000'
end

setup "an allowed rate limit event is not a limit"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$LIMIT_ALLOWED" 1
script_done 2
wrapper
expect_event '.tool == "run" and .result != "limit"'
grep -qF "You were interrupted." "$STUB_LOG" || fail "crash nudge missing"
end

setup "an old limit event in the stream does not cause a new sleep"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
limit_line $((LOOP_NOW + 500)) > "$LOGS/po-stream.jsonl"
script 1 "$RESULT_OK" 1
script_done 2
wrapper
if grep -q 560 <<< "$OUTPUT"; then fail "slept on the old limit"; fi
if [ -e "$JOURNAL/events.jsonl" ] && grep -q '"result":"limit"' "$JOURNAL/events.jsonl"; then fail "recorded the old limit"; fi
end

setup "a crash sleeps 60 and nudges to re-read the roadmap"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "" 3
script_done 2
wrapper
expect_status 0
expect_output 60
grep -qF "claude -p You were interrupted. Re-read ROADMAP.md and the open decisions file, then continue. --resume $UUID" "$STUB_LOG" || fail "crash nudge missing"
end

setup "crashes wait 60 seconds, doubling up to 1800, and 10 in a row stop with 1"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
for n in 1 2 3 4 5 6 7 8 9 10 11; do script_exit $n 1; done
wrapper
expect_status 1
expect_calls 10
expect_output "60
120
240
480
960
1800
1800
1800
1800"
expect_event '.tool == "run" and .result == "crashes" and .exit == 1'
end

setup "9 crashes do not stop"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
for n in 1 2 3 4 5 6 7 8 9; do script_exit $n 1; done
script_done 10
wrapper
expect_status 0
expect_calls 10
end

setup "a call that does not crash starts the wait at 60 again"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
for n in 1 2 3; do script_exit $n 1; done
script_exit 4 0
script_exit 5 1
script_done 6
wrapper
expect_status 0
expect_output "60
120
240
60
60"
end

setup "a limit exit resets the crash streak"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
for n in 1 2 3 4 5 6 7 8 9; do script_exit $n 1; done
script 10 "$(limit_line $((LOOP_NOW + 10)))" 1
for n in 11 12 13 14 15 16 17 18 19; do script_exit $n 1; done
script_done 20
wrapper
expect_status 0
expect_calls 20
end

setup "a zero exit resets the crash streak"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
for n in 1 2 3 4 5 6 7 8 9; do script_exit $n 1; done
script_exit 10 0
for n in 11 12 13 14 15 16 17 18 19; do script_exit $n 1; done
script_done 20
wrapper
expect_status 0
expect_calls 20
end

setup "7 days after started-at stop with 1"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
echo $((LOOP_NOW - 604800)) > "$STATE/started-at"
wrapper
expect_status 1
expect_calls 0
expect_event '.tool == "run" and .result == "days"'
end

setup "each call runs under a timeout of the seconds left in the 7 days"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
echo $((LOOP_NOW - 4800)) > "$STATE/started-at"
script_done 1
wrapper
expect_status 0
grep -qF "timeout 600000 claude -p " "$STUB_LOG" || fail "the call did not run under a timeout of 600000 seconds"
end

setup "a call that would outlast the 7 days is cut and stops with days"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
echo $((LOOP_NOW - 604000)) > "$STATE/started-at"
export STUB_TIMEOUT_EXPIRE_ON=" 800 claude "
script_done 1
script_done 2
wrapper
expect_status 1
expect_calls 0
grep -qF "timeout 800 claude -p " "$STUB_LOG" || fail "the call did not run under a timeout of 800 seconds"
expect_event '.tool == "run" and .result == "days" and .exit == 1'
end

setup "just under 7 days keeps going"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
echo $((LOOP_NOW - 604799)) > "$STATE/started-at"
script_done 1
wrapper
expect_status 0
expect_calls 1
end

setup "the first start writes started-at"
rm "$STATE/started-at"
script_done 1
wrapper
expect_status 0
[ "$(cat "$STATE/started-at")" = "$LOOP_NOW" ] || fail "started-at is $(cat "$STATE/started-at")"
end

setup "a bad started-at stops with 2"
echo "yesterday" > "$STATE/started-at"
wrapper
expect_status 2
expect_calls 0
end

event_line() {
  jq -cn --argjson issue "$1" --arg result "$3" --arg tool "$2" \
    '{at: "2026-12-01T10:00:00Z", tool: $tool, result: $result, seconds: 1, issue: $issue, feature: "F01"}' >> "$JOURNAL/events.jsonl"
}

builds() {
  local n
  for ((n = 1; n <= $1; n++)); do
    event_line "$n" po-approve ok
    [ "$n" -gt "$2" ] || event_line "$n" outcome merged
  done
}

setup "40 builds, none open: stop with 1"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
builds 40 40
wrapper
expect_status 1
expect_calls 0
expect_event '.tool == "run" and .result == "budget"'
end

setup "40 builds with one still open: keep going"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
builds 40 39
script_done 1
wrapper
expect_status 0
expect_calls 1
end

setup "39 builds: keep going"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
builds 39 39
script_done 1
wrapper
expect_status 0
expect_calls 1
end

setup "the oauth token never reaches argv, the log, the stream or the events"
echo "$UUID" > "$STATE/session-id"
touch "$STATE/session-started"
script 1 "$RESULT_OK" 1
script_done 2
wrapper
grep -q "token in env" "$STUB_LOG" || fail "the token was not passed in the environment"
if grep -q tok-claude-secret "$STUB_LOG" "$LOGS"/* "$JOURNAL/events.jsonl" 2> /dev/null; then fail "token leaked"; fi
if grep -q tok-claude-secret <<< "$OUTPUT"; then fail "token printed"; fi
end

finish
