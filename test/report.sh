#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

REPORT_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret)
OWNERS="GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1"

report() {
  OUTPUT=$(env "${REPORT_ENV[@]}" LOGS="$LOGS" PATH="$HERE/stubs:$PATH" bash "$ROOT/report/report.sh" 2>&1)
  STATUS=$?
}

report_case() {
  begin "$1"
  LOGS="$CASE_DIR/logs"
  mkdir -p "$LOGS"
}

event() {
  jq -cn --arg at "$1" --arg tool "$2" --arg result "$3" --argjson seconds "$4" --argjson extra "${5:-{\}}" \
    '{at: $at, tool: $tool, result: $result, seconds: $seconds} + $extra' >> "$JOURNAL/events.jsonl"
}

usage_line() {
  jq -cn --arg id "$1" --arg at "${2:-}" --argjson usage "$3" \
    '{type: "assistant", message: {id: $id, usage: $usage, content: []}} + (if $at == "" then {} else {loop_at: $at} end)' >> "$LOGS/po-stream.jsonl"
}

issue_answer() {
  answer "GET /repos/ownerone/app/issues/$1" "$(jq -cn --argjson n "$1" '{number: $n, title: "T", state: "open", user: {login: "po"}, created_at: "2026-12-01T00:00:00Z", labels: []}')"
}

comments_answer() {
  local number=$1 login=$2 body=$3
  answer "GET /repos/ownerone/app/issues/$number/comments?limit=50&page=1" \
    "$(jq -cn --arg login "$login" --arg body "$body" '[{user: {login: $login}, body: $body, created_at: "2026-12-01T10:00:00Z"}]')"
}

owners_answer() {
  answer "$OWNERS" '[
    {"number": 3, "title": "[F02] Which provider | really?", "state": "closed", "created_at": "2026-12-02T10:15:00Z", "closed_at": "2026-12-02T13:15:00+01:00"},
    {"number": 7, "title": "[ALL] Budget", "state": "open", "created_at": "2026-12-03T08:00:00Z", "closed_at": null}
  ]'
}

fixture() {
  event 2026-12-01T10:00:00Z po-issue-open ok 2 '{"issue":4,"feature":"F01"}'
  event 2026-12-01T10:05:00Z po-approve ok 1 '{"issue":4,"feature":"F01"}'
  event 2026-12-01T10:20:00Z po-wait changes 900 '{"count":1}'
  event 2026-12-01T10:30:00Z po-merge ok 3 '{"pr":5,"issue":4,"feature":"F01","sha":"a"}'
  event 2026-12-01T10:30:01Z outcome merged 3 '{"issue":4,"feature":"F01","why":"ok"}'
  event 2026-12-02T09:00:00Z po-issue-open ok 2 '{"issue":6,"feature":"F02"}'
  event 2026-12-02T09:10:00Z po-approve ok 1 '{"issue":6,"feature":"F02"}'
  event 2026-12-02T09:40:00Z outcome failed 5 '{"issue":6,"feature":"F02","why":"no"}'
  event 2026-12-02T09:50:00Z po-approve ok 1 '{"issue":6,"feature":"F02"}'
  event 2026-12-02T10:10:00Z outcome agent-error 1 '{"issue":6,"feature":"F02","why":"err"}'
  event 2026-12-02T10:15:00Z po-ask-owner ok 1 '{"feature":"F02","owner_issue":3}'
  usage_line m1 2026-12-01T09:00:00Z '{"input_tokens":10,"output_tokens":1}'
  usage_line m1 2026-12-01T09:00:01Z '{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}'
  echo '{"type":"user","loop_at":"2026-12-01T09:00:02Z"}' >> "$LOGS/po-stream.jsonl"
  echo 'plain text' >> "$LOGS/po-stream.jsonl"
  usage_line m2 2026-12-01T10:10:00Z '{"input_tokens":1,"output_tokens":2}'
  usage_line m3 2026-12-02T09:30:00Z '{"input_tokens":1000,"output_tokens":0}'
  usage_line m4 "" '{"output_tokens":7}'
  issue_answer 4
  issue_answer 5
  issue_answer 6
  comments_answer 4 factory "Spec ready. model \`m\`, 12 turns, 340 s, estimated \$0.41 (the subscription is not billed per run)"
  comments_answer 5 factory "Built. model \`m\`, 20 turns, 100 s, estimated \$1.255 (the subscription is not billed per run)"
  answer "GET /repos/ownerone/app/issues/6/comments?limit=50&page=1" '[]'
  owners_answer
  export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues/6"
}

echo "report.sh"

report_case "a full journal gives the expected report"
fixture
report
expect_status 0
if ! diff -u "$HERE/fixtures/REPORT.md" "$JOURNAL/REPORT.md" > "$CASE_DIR/diff"; then
  fail "REPORT.md differs from the fixture"
  OUTPUT=$(cat "$CASE_DIR/diff")
fi
end

report_case "the report is written without leftovers and without the token"
fixture
report
for leftover in "$JOURNAL"/*.tmp; do
  [ ! -e "$leftover" ] || fail "temp file left: $leftover"
done
if grep -q tok-po-secret <<< "$OUTPUT"; then fail "token printed"; fi
if grep -rq tok-po-secret "$JOURNAL"; then fail "token in the journal"; fi
end

report_case "an item whose comments cannot be read is noted and the report still comes"
fixture
report
expect_status 0
grep -qF -- "- comments unavailable for #6" "$JOURNAL/REPORT.md" || fail "no note for #6"
end

report_case "comments of other authors are not counted"
fixture
comments_answer 4 someone "model \`m\`, 99 turns, 999 s, estimated \$9.99"
report
grep -qF "| F01 | 1 | 1 | 0 | 0 | 1801 | 3 | 20 | 100 | 1.26 |" "$JOURNAL/REPORT.md" || fail "foreign comment counted: $(grep '^| F01' "$JOURNAL/REPORT.md")"
end

report_case "the wrapper's run events are left out of the tool table and the longest events"
fixture
event 2026-12-03T10:00:00Z run limit 86400 '{"sleep":900}'
event 2026-12-03T10:00:01Z run crashes 99999 '{"exit":1}'
report
expect_status 0
if grep -q '^| run |' "$JOURNAL/REPORT.md"; then fail "run is in a table: $(grep '^| run |' "$JOURNAL/REPORT.md")"; fi
grep -qF "| po-wait | changes | 900 |" "$JOURNAL/REPORT.md" || fail "the longest event is not po-wait"
grep -qF "Events from 2026-12-01T10:00:00Z to 2026-12-03T10:00:01Z." "$JOURNAL/REPORT.md" || fail "the run events left the wall time"
end

report_case "a failing needs-owner list is noted"
fixture
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues*"
report
expect_status 0
grep -qF -- "- needs-owner issues unavailable" "$JOURNAL/REPORT.md" || fail "no needs-owner note"
end

report_case "no events and no stream still give a report"
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "No events yet." "$JOURNAL/REPORT.md" || fail "no empty note"
end

report_case "a stream without timestamps counts as unknown feature and unknown day"
usage_line only "" '{"input_tokens":3,"output_tokens":4}'
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "| (unknown) | 0 | 0 | 0 | 0 | 0 | 7 | 0 | 0 | 0.00 |" "$JOURNAL/REPORT.md" || fail "unknown feature row"
if grep -qF "(planning)" "$JOURNAL/REPORT.md"; then fail "planning row for untimed lines"; fi
grep -qF "| (unknown) | 7 |" "$JOURNAL/REPORT.md" || fail "unknown day row"
end

report_case "a message split over several lines counts once, its last line"
usage_line same 2026-12-01T09:00:00Z '{"output_tokens":1}'
usage_line same 2026-12-01T09:00:05Z '{"output_tokens":50}'
answer "$OWNERS" '[]'
report
grep -qF "| 2026-12-01 | 50 |" "$JOURNAL/REPORT.md" || fail "message counted wrongly"
end

report_case "a pull request without a feature takes the feature of its issue"
event 2026-12-01T10:00:00Z po-approve ok 1 '{"issue":4,"feature":"F01"}'
event 2026-12-01T10:40:00Z po-close ok 1 '{"pr":9,"issue":4}'
issue_answer 4
issue_answer 9
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" '[]'
comments_answer 9 factory "model \`m\`, 5 turns, 50 s, estimated \$0.10"
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "| F01 | 1 | 0 | 0 | 0 | 2400 | 0 | 5 | 50 | 0.10 |" "$JOURNAL/REPORT.md" || fail "F01 row: $(grep '^| F01' "$JOURNAL/REPORT.md")"
if grep -qF "(unattributed)" "$JOURNAL/REPORT.md"; then fail "unattributed row for a known pull request"; fi
end

report_case "comments of an item with no known feature go to the unattributed row"
event 2026-12-01T10:00:00Z po-issue-comment ok 1 '{"issue":8}'
issue_answer 8
comments_answer 8 factory "model \`m\`, 3 turns, 30 s, estimated \$0.20"
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "| (unattributed) | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 30 | 0.20 |" "$JOURNAL/REPORT.md" || fail "unattributed row"
end

report_case "assistant messages without an id count once per line"
echo '{"type":"assistant","loop_at":"2026-12-01T09:00:00Z","message":{"usage":{"output_tokens":4}}}' >> "$LOGS/po-stream.jsonl"
echo '{"type":"assistant","loop_at":"2026-12-01T09:00:01Z","message":{"usage":{"output_tokens":6,"input_tokens":"many"}}}' >> "$LOGS/po-stream.jsonl"
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "| 2026-12-01 | 10 |" "$JOURNAL/REPORT.md" || fail "tokens: $(grep '^| 2026' "$JOURNAL/REPORT.md")"
end

report_case "a non-string loop_at counts as missing"
echo '{"type":"assistant","loop_at":5,"message":{"id":"x","usage":{"output_tokens":4}}}' >> "$LOGS/po-stream.jsonl"
answer "$OWNERS" '[]'
report
expect_status 0
grep -qF "| (unknown) | 4 |" "$JOURNAL/REPORT.md" || fail "unknown day row"
end

report_case "unreadable event lines are skipped and counted"
fixture
{
  echo '{"at":5,"tool":"x","result":"ok"}'
  echo '{"tool":"po-done","result":"ok"}'
  printf '{"at":"2026-12-02T10:1'
} >> "$JOURNAL/events.jsonl"
report
expect_status 0
grep -qF -- "- 3 unreadable event lines skipped" "$JOURNAL/REPORT.md" || fail "no skipped note"
grep -qF "| F01 | 1 | 1 | 0 | 0 | 1801 | 3 | 32 | 440 | 1.67 |" "$JOURNAL/REPORT.md" || fail "rows changed by the bad lines"
end

report_case "a malformed environment stops with 2 and writes nothing"
OUTPUT=$(env FORGE_URL=nope APP_REPO=ownerone/app PO_TOKEN=t LOGS="$LOGS" PATH="$HERE/stubs:$PATH" bash "$ROOT/report/report.sh" 2>&1)
STATUS=$?
expect_status 2
[ ! -e "$JOURNAL/REPORT.md" ] || fail "report written"
end

finish
