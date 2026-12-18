#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

export TZ=UTC LOG_FOLLOW=cat LOOP_NOW=1796904000

watch() {
  begin "$1"
  export LOGS="$CASE_DIR/logs" STATE="$CASE_DIR/state"
  export FORGE_URL=http://forge.test APP_REPO=acme/app PO_TOKEN=secret-po-token
  mkdir -p "$LOGS" "$STATE"
  cat > "$LOGS/app.log"
}

go() {
  OUTPUT=$(PATH="$HERE/stubs:$PATH" bash "$ROOT/logwatch/logwatch.sh" 2>&1)
  STATUS=$?
}

created() {
  grep -c 'curl POST /repos/acme/app/issues' "$STUB_LOG"
}

expect_created() {
  local count
  count=$(created)
  if [ "$count" -ne "$1" ]; then fail "$count issues created, expected $1"; fi
}

posted_body() {
  sed -n 's/^curl POST \/repos\/acme\/app\/issues //p' "$STUB_LOG" | sed -n "${1}p"
}

sha_of() {
  if command -v sha1sum > /dev/null 2>&1; then
    printf '%s' "$1" | sha1sum | cut -d' ' -f1
  else
    printf '%s' "$1" | shasum -a 1 | cut -d' ' -f1
  fi
}

seen_count() {
  if [ -f "$STATE/logwatch-seen" ]; then wc -l < "$STATE/logwatch-seen" | tr -d ' '; else echo 0; fi
}

echo "logwatch.sh"

watch "a pino error line opens one issue" <<'LOG'
{"level":50,"time":1,"msg":"Payment failed for order 1234"}
LOG
answer "POST /repos/acme/app/issues" '{"number":41}'
go
expect_status 0
expect_created 1
if ! grep -q '"title":"Error: Payment failed for order 1234"' "$STUB_LOG"; then fail "title missing"; fi
body=$(posted_body 1 | jq -r '.body')
case $body in
  "Source: logwatch
Fingerprint: "*) ;;
  *) fail "body does not start with the source and fingerprint: $body" ;;
esac
if ! grep -qF 'opened 41' "$LOGS/logwatch.log"; then fail "no log entry"; fi
expect_no_log "secret-po-token"
case $OUTPUT in *secret-po-token*) fail "token printed" ;; esac
end

watch "the body holds the line in a fenced block" <<'LOG'
{"level":"error","msg":"boom 7"}
LOG
answer "POST /repos/acme/app/issues" '{"number":1}'
go
body=$(posted_body 1 | jq -r '.body')
expected_fp=$(sha_of 'boom N')
ticks='```'
expected=$(printf 'Source: logwatch\nFingerprint: %s\n\n%s\n{"level":"error","msg":"boom 7"}\n%s' "$expected_fp" "$ticks" "$ticks")
if [ "$body" != "$expected" ]; then fail "body '$body' differs from '$expected'"; fi
end

watch "the same message with another number opens no second issue" <<'LOG'
{"level":50,"msg":"Timeout after 30 seconds on request 991"}
{"level":50,"msg":"Timeout after 45 seconds on request 12"}
LOG
answer "POST /repos/acme/app/issues" '{"number":2}'
go
expect_created 1
expect_output ""
end

watch "a fingerprint seen in an earlier run opens nothing" <<'LOG'
{"level":50,"msg":"Disk full on node 3"}
LOG
answer "POST /repos/acme/app/issues" '{"number":3}'
go
rm -f "$STUB_LOG"
: > "$STUB_LOG"
go
expect_created 0
end

watch "fatal, level 60, and the err.message fallback are errors" <<'LOG'
{"level":"fatal","msg":"Out of memory"}
{"level":60,"msg":"Cannot bind port"}
{"level":50,"err":{"message":"Connection refused"}}
{"level":"50","msg":"Numeric string level"}
LOG
answer "POST /repos/acme/app/issues" '{"number":4}'
go
expect_created 4
end

watch "info, warn, other numbers and other level words are not errors" <<'LOG'
{"level":30,"msg":"Request served"}
{"level":"info","msg":"Started"}
{"level":40,"msg":"Slow"}
{"level":"warn","msg":"Careful"}
{"level":"critical","msg":"Not a known word"}
{"level":null,"msg":"No level"}
{"msg":"No level at all"}
LOG
go
expect_status 0
expect_created 0
end

watch "a plain line starting with an Error name is an error" <<'LOG'
TypeError: Cannot read properties of undefined (reading 'id') at 10:20
Error
Server started on port 3000
An Error happened later in the line
LOG
answer "POST /repos/acme/app/issues" '{"number":5}'
go
expect_created 2
end

watch "a JSON line that is not an object or has no message is skipped" <<'LOG'
50
"ErrorLooking"
[1,2]
null
{"level":50}
{"level":50,"msg":""}
{"level":50,"msg":12}
{"level":50,"msg":null,"err":{"message":null}}
not json {"level":50,"msg":"x"}
LOG
go
expect_status 0
expect_created 0
end

watch "a sixth new error in the hour opens nothing" <<'LOG'
{"level":50,"msg":"alpha failure"}
{"level":50,"msg":"bravo failure"}
{"level":50,"msg":"charlie failure"}
{"level":50,"msg":"delta failure"}
{"level":50,"msg":"echo failure"}
{"level":50,"msg":"foxtrot failure"}
LOG
answer "POST /repos/acme/app/issues" '{"number":6}'
go
expect_created 5
if [ "$(seen_count)" -ne 5 ]; then fail "limited error was recorded"; fi
if ! grep -qE 'limited [0-9a-f]{40}' "$LOGS/logwatch.log"; then fail "limit not logged"; fi
if [ "$(cat "$STATE/logwatch-hour")" != "2026-12-10T12 5" ]; then fail "hour file: $(cat "$STATE/logwatch-hour")"; fi
end

watch "the limited error is reported in the next hour" <<'LOG'
{"level":50,"msg":"alpha failure"}
{"level":50,"msg":"bravo failure"}
{"level":50,"msg":"charlie failure"}
{"level":50,"msg":"delta failure"}
{"level":50,"msg":"echo failure"}
{"level":50,"msg":"foxtrot failure"}
LOG
answer "POST /repos/acme/app/issues" '{"number":7}'
go
: > "$STUB_LOG"
LOOP_NOW=$((LOOP_NOW + 3600)) go
expect_created 1
if [ "$(cat "$STATE/logwatch-hour")" != "2026-12-10T13 1" ]; then fail "hour file: $(cat "$STATE/logwatch-hour")"; fi
end

watch "a forge failure counts toward the hour, is not retried that hour, and is retried the next" <<'LOG'
{"level":50,"msg":"Database unreachable"}
{"level":50,"msg":"Database unreachable"}
LOG
answer "POST /repos/acme/app/issues" '{"number":8}'
STUB_API_FAIL_ON="POST /repos/acme/app/issues" go
expect_status 0
expect_created 1
if [ "$(seen_count)" -ne 0 ]; then fail "fingerprint recorded after a failure"; fi
if [ "$(cat "$STATE/logwatch-hour")" != "2026-12-10T12 1" ]; then fail "failure not counted: $(cat "$STATE/logwatch-hour")"; fi
if ! grep -qE 'forge error [0-9a-f]{40}' "$LOGS/logwatch.log"; then fail "failure not logged"; fi
: > "$STUB_LOG"
LOOP_NOW=$((LOOP_NOW + 3600)) go
expect_created 1
if [ "$(seen_count)" -ne 1 ]; then fail "not recorded after success"; fi
end

watch "a response without an issue number counts and is not retried that hour" <<'LOG'
{"level":50,"msg":"Odd response"}
{"level":50,"msg":"Odd response"}
LOG
answer "POST /repos/acme/app/issues" '{"id":1}'
go
expect_created 1
if [ "$(seen_count)" -ne 0 ]; then fail "recorded without a number"; fi
if [ "$(cat "$STATE/logwatch-hour")" != "2026-12-10T12 1" ]; then fail "not counted: $(cat "$STATE/logwatch-hour")"; fi
end

watch "failed attempts cannot exceed five an hour" <<'LOG'
{"level":50,"msg":"a1 failure"}
{"level":50,"msg":"b failure"}
{"level":50,"msg":"c failure"}
{"level":50,"msg":"d failure"}
{"level":50,"msg":"e failure"}
{"level":50,"msg":"f failure"}
{"level":50,"msg":"g failure"}
LOG
STUB_API_FAIL_ON="POST /repos/acme/app/issues" go
expect_created 5
end

watch "a read-only state directory still caps at five an hour" <<'LOG'
{"level":50,"msg":"alpha failure"}
{"level":50,"msg":"alpha failure"}
{"level":50,"msg":"bravo failure"}
{"level":50,"msg":"charlie failure"}
{"level":50,"msg":"delta failure"}
{"level":50,"msg":"echo failure"}
{"level":50,"msg":"foxtrot failure"}
{"level":50,"msg":"golf failure"}
LOG
answer "POST /repos/acme/app/issues" '{"number":15}'
mkdir "$STATE/logwatch-hour" "$STATE/logwatch-seen"
go
expect_created 5
if ! grep -q 'state write failed' "$LOGS/logwatch.log"; then fail "write failure not logged"; fi
end

watch "limited is logged once per fingerprint an hour" <<'LOG'
{"level":50,"msg":"a failure"}
{"level":50,"msg":"b failure"}
{"level":50,"msg":"c failure"}
{"level":50,"msg":"d failure"}
{"level":50,"msg":"e failure"}
{"level":50,"msg":"f failure"}
{"level":50,"msg":"f failure"}
{"level":50,"msg":"f failure"}
LOG
answer "POST /repos/acme/app/issues" '{"number":16}'
go
if [ "$(grep -c limited "$LOGS/logwatch.log")" -ne 1 ]; then fail "limited logged more than once"; fi
end

watch "mentions and issue references in the title are neutralised" <<'LOG'
{"level":50,"msg":"Hello @admin see #12 and #x"}
LOG
answer "POST /repos/acme/app/issues" '{"number":17}'
go
title=$(posted_body 1 | jq -r '.title')
if [ "$title" != "Error: Hello @ admin see # 12 and #x" ]; then fail "title: $title"; fi
end

watch "the title is one line of 80 characters with control characters as spaces" <<LOG
{"level":50,"msg":"Bad\tinput\u0007here $(printf 'z%.0s' {1..200})"}
LOG
answer "POST /repos/acme/app/issues" '{"number":9}'
go
title=$(posted_body 1 | jq -r '.title')
if [ "${#title}" -ne 87 ]; then fail "title length ${#title}"; fi
case $title in "Error: Bad input here zzz"*) ;; *) fail "title: $title" ;; esac
if [[ $title =~ [[:cntrl:]] ]]; then fail "control character in title"; fi
end

watch "the line in the body is cut at 2000 characters" <<LOG
{"level":50,"msg":"long","pad":"$(printf 'p%.0s' {1..3000})"}
LOG
answer "POST /repos/acme/app/issues" '{"number":10}'
go
body=$(posted_body 1 | jq -r '.body')
line=$(sed -n '5p' <<< "$body")
if [ "${#line}" -ne 2000 ]; then fail "line length ${#line}"; fi
end

watch "backticks in the line cannot close the fence" <<'LOG'
{"level":50,"msg":"fence ``` and ```` inside"}
LOG
answer "POST /repos/acme/app/issues" '{"number":11}'
go
body=$(posted_body 1 | jq -r '.body')
fence=$(sed -n '4p' <<< "$body")
if [ "$fence" != '`````' ]; then fail "fence '$fence'"; fi
if [ "$(sed -n '$p' <<< "$body")" != '`````' ]; then fail "closing fence differs"; fi
if [ "$(grep -c '^`````$' <<< "$body")" -ne 2 ]; then fail "fence appears in the line"; fi
end

watch "a line without backticks gets a fence of three" <<'LOG'
{"level":50,"msg":"plain"}
LOG
answer "POST /repos/acme/app/issues" '{"number":12}'
go
body=$(posted_body 1 | jq -r '.body')
if [ "$(sed -n '4p' <<< "$body")" != '```' ]; then fail "fence is not three backticks"; fi
end

watch "the message is cut at 200 characters before hashing" <<LOG
{"level":50,"msg":"$(printf 'a%.0s' {1..200})1"}
{"level":50,"msg":"$(printf 'a%.0s' {1..200})2"}
LOG
answer "POST /repos/acme/app/issues" '{"number":13}'
go
expect_created 1
end

watch "a malformed LOOP_NOW is refused" <<'LOG'
{"level":50,"msg":"x"}
LOG
LOOP_NOW=yesterday go
expect_status 2
expect_created 0
end

watch "a malformed environment is refused" <<'LOG'
{"level":50,"msg":"x"}
LOG
APP_REPO='bad repo' go
expect_status 2
end

watch "the hour is the UTC clock hour" <<'LOG'
{"level":50,"msg":"x"}
LOG
answer "POST /repos/acme/app/issues" '{"number":14}'
LOOP_NOW=1796947199 go
if [ "$(cat "$STATE/logwatch-hour")" != "2026-12-10T23 1" ]; then fail "hour file: $(cat "$STATE/logwatch-hour")"; fi
end

finish
