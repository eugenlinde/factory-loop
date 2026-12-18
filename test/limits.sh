#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

export FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret
TOOL_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret)
ISSUE_7='{"number":7,"state":"open","html_url":"https://forge.test/ownerone/app/issues/7","labels":[]}'
NEEDS_OWNER="GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1"

tool() {
  local stdin=$1 name=$2
  shift 2
  OUTPUT=$(printf '%s' "$stdin" | env "${TOOL_ENV[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

tool_without() {
  local missing=$1 name=$2
  shift 2
  OUTPUT=$(printf '' | env -u "$missing" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

counted() {
  run_script ". '$ROOT/bin/count.sh'; loop_forge; $1"
}

minute() {
  printf '2026-12-01T10:%02d:00Z' "$1"
}

approval() {
  jq -cn --arg at "$(minute "$3")" --argjson issue "$1" --arg feature "$2" \
    '{at: $at, tool: "po-approve", result: "ok", seconds: 1, issue: $issue, feature: $feature}' >> "$JOURNAL/events.jsonl"
}

refused_approval() {
  jq -cn --arg at "$(minute "$3")" --argjson issue "$1" --arg feature "$2" \
    '{at: $at, tool: "po-approve", result: "refused", seconds: 1, issue: $issue, feature: $feature}' >> "$JOURNAL/events.jsonl"
}

outcome() {
  jq -cn --arg at "$(minute "$3")" --argjson issue "$1" --arg result "$2" \
    '{at: $at, tool: "outcome", result: $result, seconds: 1, issue: $issue, feature: "F01", why: "x"}' >> "$JOURNAL/events.jsonl"
}

owner_issues() {
  answer "$NEEDS_OWNER" "$1"
}

closed_issue() {
  jq -cn --arg title "$1" --arg closed "$2" '{number: 1, title: $title, state: "closed", closed_at: $closed}'
}

builds_with_outcomes() {
  local first=$1 feature=$2 result=$3 count=$4 n
  for ((n = 0; n < count; n++)); do
    approval $((first + n)) "$feature" $((first + n))
    outcome $((first + n)) "$result" $((first + n))
  done
}

approve_ready() {
  answer "GET /repos/ownerone/app/issues/7" "$ISSUE_7"
  answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":5,"name":"approved"}]'
}

echo "count_builds"

begin "approvals of the feature are counted, other features are not"
approval 1 F02 1
approval 2 F02 2
approval 3 F03 3
counted "count_builds F02"
expect_status 0
expect_output 2
end

begin "refused and errored approvals are not builds"
approval 1 F02 1
refused_approval 2 F02 2
counted "count_builds F02"
expect_output 1
end

begin "a closed needs-owner issue for the feature, newer than the builds, resets the count"
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T10:30:00Z')]"
counted "count_builds F02"
expect_output 0
approval 4 F02 40
counted "count_builds F02"
expect_output 1
end

begin "a closed issue older than the builds does not reset the count"
approval 1 F02 5
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T10:01:00Z')]"
counted "count_builds F02"
expect_output 1
end

begin "an open issue, another feature's issue and an [ALL] issue do not reset the count"
approval 1 F02 1
owner_issues "[$(jq -cn '{number: 1, title: "[F02] Open", state: "open", closed_at: null}'), $(closed_issue '[F03] Other' '2026-12-01T10:30:00Z'), $(closed_issue '[ALL] Everything' '2026-12-01T10:30:00Z')]"
counted "count_builds F02"
expect_output 1
end

begin "times are compared as instants: a +02:00 offset closed_at that is earlier in UTC does not reset"
approval 1 F02 1
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T10:05:00+02:00')]"
counted "count_builds F02"
expect_output 1
end

begin "a +02:00 offset closed_at that is later in UTC resets, fractions are ignored"
approval 1 F02 1
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T12:30:00.123456+02:00')]"
counted "count_builds F02"
expect_output 0
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T10:30:00.5Z')]"
counted "count_builds F02"
expect_output 0
end

begin "the newest of several closed issues counts"
approval 1 F02 1
approval 2 F02 20
owner_issues "[$(closed_issue '[F02] Old' '2026-12-01T10:05:00Z'), $(closed_issue '[F02] Older' '2026-12-01T10:02:00Z')]"
counted "count_builds F02"
expect_output 1
end

begin "a build whose first outcome is agent-error is not counted"
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
outcome 2 agent-error 4
counted "count_builds F02"
expect_output 2
end

begin "a build without an outcome yet counts, so does one with failed or merged"
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
outcome 2 failed 4
outcome 3 merged 5
counted "count_builds F02"
expect_output 3
end

begin "an outcome of another issue, or one before the approval, does not excuse a build"
outcome 1 agent-error 1
approval 1 F02 2
approval 2 F02 3
outcome 3 agent-error 4
counted "count_builds F02"
expect_output 2
end

begin "a re-approved issue: the first outcome after each approval decides"
approval 5 F02 1
outcome 5 agent-error 2
approval 5 F02 3
counted "count_builds F02"
expect_output 1
outcome 5 failed 4
outcome 5 agent-error 5
counted "count_builds F02"
expect_output 1
end

begin "two approves of one issue with no outcome between: an agent-error excuses only the second"
approval 5 F02 1
approval 5 F02 2
outcome 5 agent-error 3
counted "count_builds F02"
expect_output 1
end

begin "two approves of one issue with no outcome between: one failed outcome is one failed build, not two"
approval 5 F02 1
approval 5 F02 2
outcome 5 failed 3
counted "count_builds F02"
expect_output 2
counted "count_fail_streak"
expect_output 1
end

begin "a forge failure while counting fails"
approval 1 F02 1
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues*"
counted "count_builds F02"
unset STUB_API_FAIL_ON
expect_status 1
end

begin "a bad feature id is refused"
counted "count_builds F2"
expect_status 2
end

echo "count_fail_streak"

begin "trailing failures are counted"
outcome 1 merged 1
outcome 2 failed 2
outcome 3 failed 3
counted "count_fail_streak"
expect_output 2
end

begin "a merge resets the streak"
builds_with_outcomes 1 F01 failed 3
outcome 10 merged 10
builds_with_outcomes 11 F02 failed 2
counted "count_fail_streak"
expect_output 2
end

begin "agent-error outcomes are skipped"
outcome 1 failed 1
outcome 2 agent-error 2
outcome 3 failed 3
outcome 4 agent-error 4
counted "count_fail_streak"
expect_output 2
end

begin "a merge followed by an agent-error leaves the streak at zero"
outcome 1 failed 1
outcome 2 merged 2
outcome 3 agent-error 3
counted "count_fail_streak"
expect_output 0
end

begin "a closed [ALL] issue newer than the failures resets, older does not"
outcome 1 failed 10
outcome 2 failed 11
owner_issues "[$(closed_issue '[ALL] Stop' '2026-12-01T10:12:00Z')]"
counted "count_fail_streak"
expect_output 0
outcome 3 failed 13
counted "count_fail_streak"
expect_output 1
owner_issues "[$(closed_issue '[ALL] Stop' '2026-12-01T10:05:00Z')]"
counted "count_fail_streak"
expect_output 3
end

begin "a closed feature issue does not reset the streak"
outcome 1 failed 1
owner_issues "[$(closed_issue '[F01] Stop' '2026-12-01T10:30:00Z')]"
counted "count_fail_streak"
expect_output 1
end

begin "no events means zero"
counted "count_fail_streak"
expect_output 0
end

echo "count_total"

begin "all approvals count, minus agent-error builds and non-ok approvals"
approval 1 F01 1
approval 2 F02 2
approval 3 F03 3
refused_approval 4 F03 4
outcome 2 agent-error 5
counted "count_total"
expect_output 2
end

begin "closed needs-owner issues do not reset the total"
approval 1 F01 1
owner_issues "[$(closed_issue '[ALL] Stop' '2026-12-01T10:30:00Z')]"
counted "count_total"
expect_output 1
end

echo "loop_outcome"

begin "an outcome event carries the issue, the feature of the issue and the reason"
approval 5 F03 1
counted "loop_outcome 5 failed 'review failed twice'"
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 5 and .feature == "F03" and .why == "review failed twice"'
end

begin "merged and agent-error are accepted"
approval 5 F03 1
approval 6 F03 2
counted "loop_outcome 5 merged 'ok'"
expect_status 0
counted "loop_outcome 6 agent-error 'run ended with an error'"
expect_status 0
expect_event '.tool == "outcome" and .result == "merged" and .issue == 5'
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 6'
end

begin "an issue whose latest approve already has an outcome gets no second one"
approval 5 F03 1
counted "loop_outcome 5 failed 'first'"
counted "loop_outcome 5 merged 'second'"
expect_status 0
expect_output ""
[ "$(wc -l < "$JOURNAL/events.jsonl" | tr -d ' ')" = 2 ] || fail "a second outcome was written"
end

begin "a re-approve opens room for one more outcome"
approval 5 F03 1
counted "loop_outcome 5 failed 'first'"
approval 5 F03 2
counted "loop_outcome 5 failed 'second'"
counted "loop_outcome 5 failed 'third'"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" = 2 ] || fail "wrong number of outcomes"
end

begin "an issue with no ok approve gets no outcome and no error"
refused_approval 5 F03 1
counted "loop_outcome 5 failed 'x'"
expect_status 0
expect_output ""
counted "loop_outcome 9 failed 'x'"
expect_status 0
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "an outcome was written"; fi
end

begin "unreadable events make loop_outcome fail, not record nothing in silence"
approval 4 F01 1
printf '{"tool": broken\n' >> "$JOURNAL/events.jsonl"
counted "loop_outcome 4 failed why"
expect_status 1
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "an outcome was recorded"; fi
end

begin "a bad issue, result or reason writes no event"
counted "loop_outcome 0 failed why"
expect_status 2
counted "loop_outcome 5 done why"
expect_status 2
counted "loop_outcome 5 failed ''"
expect_status 2
counted "loop_outcome 5 failed \"\$(printf 'a\\nb')\""
expect_status 2
[ ! -e "$JOURNAL/events.jsonl" ] || fail "an event was written"
end

echo "po-approve"

begin "an approve labels the issue and records the feature"
approve_ready
tool "" po-approve 7 F03
expect_status 0
expect_log_exactly \
  "curl GET /repos/ownerone/app/issues/7" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/labels?limit=50&page=1" \
  'curl POST /repos/ownerone/app/issues/7/labels {"labels":[5]}'
expect_event '.tool == "po-approve" and .result == "ok" and .issue == 7 and .feature == "F03"'
end

begin "a re-approve deletes the label before adding it"
answer "GET /repos/ownerone/app/issues/7" '{"number":7,"state":"open","html_url":"https://forge.test/ownerone/app/issues/7","labels":[{"name":"approved"}]}'
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":5,"name":"approved"}]'
tool "" po-approve 7 F03
expect_status 0
expect_log_exactly \
  "curl GET /repos/ownerone/app/issues/7" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1" \
  "curl GET /repos/ownerone/app/labels?limit=50&page=1" \
  "curl DELETE /repos/ownerone/app/issues/7/labels/5" \
  "curl GET /repos/ownerone/app/labels?limit=50&page=1" \
  'curl POST /repos/ownerone/app/issues/7/labels {"labels":[5]}'
end

begin "the feature in the issue body is not read: approved as F03, recorded as F03"
answer "GET /repos/ownerone/app/issues/7" '{"number":7,"state":"open","html_url":"https://forge.test/ownerone/app/issues/7","body":"Feature: F09\n\nBuild it","labels":[]}'
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":5,"name":"approved"}]'
tool "" po-approve 7 F03
expect_status 0
expect_event '.tool == "po-approve" and .issue == 7 and .feature == "F03"'
if grep -q F09 "$JOURNAL/events.jsonl"; then fail "F09 was recorded"; fi
end

begin "the 4th approve of a feature is refused with one line and an event"
approve_ready
builds_with_outcomes 1 F02 failed 1
builds_with_outcomes 2 F02 merged 1
approval 3 F02 3
tool "" po-approve 7 F02
expect_status 3
expect_output "po-approve: F02 has used its 3 builds; block it and run po-ask-owner F02"
expect_no_log "POST"
expect_no_log "DELETE"
expect_event '.tool == "po-approve" and .result == "refused" and .issue == 7 and .feature == "F02"'
end

begin "a refused approve does not count as a build"
approve_ready
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
tool "" po-approve 7 F02
expect_status 3
tool "" po-approve 7 F02
expect_status 3
counted "count_builds F02"
expect_output 3
end

begin "after a newer closed [F02] issue the feature may be approved again"
approve_ready
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
owner_issues "[$(closed_issue '[F02] Stuck' '2026-12-01T10:30:00Z')]"
tool "" po-approve 7 F02
expect_status 0
end

begin "an agent-error build does not use up a build"
approve_ready
approval 1 F02 1
approval 2 F02 2
approval 3 F02 3
outcome 3 agent-error 4
tool "" po-approve 7 F02
expect_status 0
end

begin "5 failed builds across features refuse another feature"
approve_ready
builds_with_outcomes 1 F01 failed 2
builds_with_outcomes 3 F02 failed 2
builds_with_outcomes 5 F03 failed 1
tool "" po-approve 7 F04
expect_status 3
expect_output "po-approve: 5 failed builds in a row; run po-ask-owner ALL and wait"
expect_no_log "POST"
expect_event '.tool == "po-approve" and .result == "refused" and .feature == "F04"'
end

begin "4 failed builds in a row are still allowed"
approve_ready
builds_with_outcomes 1 F01 failed 2
builds_with_outcomes 3 F02 failed 2
tool "" po-approve 7 F04
expect_status 0
end

begin "a merge in between keeps 5 failures from stopping the loop"
approve_ready
builds_with_outcomes 1 F01 failed 3
builds_with_outcomes 4 F02 merged 1
builds_with_outcomes 5 F03 failed 2
tool "" po-approve 7 F04
expect_status 0
end

begin "a closed [ALL] issue lifts the failure stop"
approve_ready
builds_with_outcomes 1 F01 failed 2
builds_with_outcomes 3 F02 failed 2
builds_with_outcomes 5 F03 failed 1
owner_issues "[$(closed_issue '[ALL] Continue' '2026-12-01T10:30:00+00:00')]"
tool "" po-approve 7 F04
expect_status 0
end

agent_errors_on() {
  local issue=$1 feature=$2 first=$3 count=$4 n
  for ((n = 0; n < count; n++)); do
    approval "$issue" "$feature" $((first + 2 * n))
    outcome "$issue" agent-error $((first + 2 * n + 1))
  done
}

begin "an issue with 3 agent errors in a row is refused with one line and an event"
approve_ready
agent_errors_on 7 F04 1 3
tool "" po-approve 7 F04
expect_status 3
expect_output "po-approve: issue 7 failed with an agent error 3 times in a row; run po-ask-owner F04 and wait"
expect_no_log "POST"
expect_event '.tool == "po-approve" and .result == "refused" and .issue == 7 and .feature == "F04"'
end

begin "2 agent errors in a row, or 3 with a finished re-run between, are allowed"
approve_ready
agent_errors_on 7 F04 1 2
tool "" po-approve 7 F04
expect_status 0
rm -f "$JOURNAL/events.jsonl"
agent_errors_on 7 F04 1 2
approval 7 F04 5
outcome 7 failed 6
agent_errors_on 7 F04 7 1
tool "" po-approve 7 F04
expect_status 0
end

begin "agent errors of other issues do not count toward an issue's 3"
approve_ready
agent_errors_on 8 F04 1 2
agent_errors_on 9 F04 5 2
agent_errors_on 7 F04 9 2
tool "" po-approve 7 F04
expect_status 0
end

begin "a closed needs-owner issue for the feature, newer than the agent errors, resets the count"
approve_ready
agent_errors_on 7 F04 1 3
owner_issues "[$(closed_issue '[F04] Agent errors' '2026-12-01T10:30:00Z')]"
tool "" po-approve 7 F04
expect_status 0
end

begin "a closed needs-owner issue of another feature or older than the errors does not reset"
approve_ready
agent_errors_on 7 F04 10 3
owner_issues "[$(closed_issue '[F05] Other' '2026-12-01T10:30:00Z'), $(closed_issue '[F04] Old' '2026-12-01T10:05:00Z')]"
tool "" po-approve 7 F04
expect_status 3
end

begin "a pull request or an issue that is not open is refused with an event and no label"
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":5,"name":"approved"}]'
answer "GET /repos/ownerone/app/issues/7" '{"number":7,"state":"open","html_url":"https://forge.test/ownerone/app/pulls/7","labels":[]}'
tool "" po-approve 7 F04
expect_status 3
expect_output "po-approve: 7 is a pull request, not an issue"
answer "GET /repos/ownerone/app/issues/7" '{"number":7,"state":"closed","html_url":"https://forge.test/ownerone/app/issues/7","labels":[]}'
tool "" po-approve 7 F04
expect_status 3
expect_output "po-approve: issue 7 is not open"
expect_no_log "POST"
expect_event '.tool == "po-approve" and .result == "refused" and .issue == 7'
end

begin "an issue opened for another feature is refused; an issue with no known feature is not"
approve_ready
jq -cn '{at: "2026-12-01T10:00:00Z", tool: "po-issue-open", result: "ok", seconds: 1, issue: 7, feature: "F02"}' >> "$JOURNAL/events.jsonl"
tool "" po-approve 7 F04
expect_status 3
expect_output "po-approve: issue 7 belongs to F02, not F04"
expect_no_log "POST"
tool "" po-approve 7 F02
expect_status 0
rm "$JOURNAL/events.jsonl"
tool "" po-approve 7 F04
expect_status 0
end

begin "40 builds refuse, 39 do not"
approve_ready
for n in $(seq 1 39); do
  approval "$((n + 100))" "F$(printf '%02d' $(((n - 1) / 2 + 1)))" "$n"
  outcome "$((n + 100))" merged "$n"
done
tool "" po-approve 7 F30
expect_status 0
tool "" po-approve 7 F30
expect_status 3
expect_output "po-approve: 40 builds in total; the experiment's build budget is spent"
end

begin "a forge failure while reading the needs-owner issues fails and approves nothing"
approve_ready
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues*"
tool "" po-approve 7 F02
unset STUB_API_FAIL_ON
expect_status 1
expect_no_log "POST"
expect_event '.tool == "po-approve" and .result == "error"'
end

begin "a forge failure while labelling fails with an error event"
approve_ready
export STUB_API_FAIL_ON="POST /repos/ownerone/app/issues/7/labels*"
tool "" po-approve 7 F02
unset STUB_API_FAIL_ON
expect_status 1
expect_event '.tool == "po-approve" and .result == "error"'
end

begin "bad arguments and a missing environment make no forge call and no event"
tool "" po-approve 0 F02
expect_status 2
tool "" po-approve 7 F2
expect_status 2
tool "" po-approve 7 ALL
expect_status 2
tool "" po-approve 7
expect_status 2
for missing in FORGE_URL APP_REPO PO_TOKEN; do
  tool_without "$missing" po-approve 7 F02
  expect_status 2
done
if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
[ ! -e "$JOURNAL/events.jsonl" ] || fail "an event was written"
end

begin "the token is never printed or journaled"
approve_ready
builds_with_outcomes 1 F02 failed 3
tool "" po-approve 7 F02
if grep -q tok-po-secret "$JOURNAL/events.jsonl"; then fail "token in the journal"; fi
case $OUTPUT in *tok-po-secret*) fail "token printed" ;; esac
end

begin "a question for the owner is never approved"
approve_ready
answer "GET /repos/ownerone/app/issues/7" '{"number":7,"title":"[F02] Key","body":"","html_url":"https://forge.test/ownerone/app/issues/7","labels":[{"name":"needs-owner"}],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
tool "" po-approve 7 F02
expect_status 3
expect_output "po-approve: issue 7 is a question for the owner"
if grep -q '^curl POST' "$STUB_LOG"; then fail "something was changed"; fi
end

echo "po-ask-owner"

begin "it creates a titled issue marked as a question for the owner, labels it and prints the number"
answer "POST /repos/ownerone/app/issues" '{"number":31}'
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":9,"name":"needs-owner"}]'
tool "F02 keeps failing review" po-ask-owner F02 "Review loop"
expect_status 0
expect_output 31
posted=$(grep '^curl POST /repos/ownerone/app/issues ' "$STUB_LOG")
json=${posted#curl POST /repos/ownerone/app/issues }
[ "$(jq -r '.title' <<< "$json")" = "[F02] Review loop" ] || fail "title was: $(jq -r '.title' <<< "$json")"
[ "$(jq -r '.body' <<< "$json")" = "F02 keeps failing review" ] || fail "body was: $(jq -r '.body' <<< "$json")"
[ "$(jq -c '.labels' <<< "$json")" = "[9]" ] || fail "not created with the label needs-owner, so the spec agent could start on it"
expect_event '.tool == "po-ask-owner" and .result == "ok" and .feature == "F02" and .owner_issue == 31'
end

begin "ALL is accepted"
answer "POST /repos/ownerone/app/issues" '{"number":32}'
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":9,"name":"needs-owner"}]'
tool "Five failures in a row" po-ask-owner ALL "Builds keep failing"
expect_status 0
expect_event '.feature == "ALL" and .owner_issue == 32'
posted=$(grep '^curl POST /repos/ownerone/app/issues ' "$STUB_LOG")
[ "$(jq -r '.title' <<< "${posted#curl POST /repos/ownerone/app/issues }")" = "[ALL] Builds keep failing" ] || fail "title"
end

begin "bad feature, empty title, empty body and a missing environment are refused with no forge call"
tool "body" po-ask-owner F2 "Title"
expect_status 2
tool "body" po-ask-owner all "Title"
expect_status 2
tool "body" po-ask-owner F02 ""
expect_status 2
tool "  " po-ask-owner F02 "Title"
expect_status 2
tool "body" po-ask-owner F02
expect_status 2
for missing in FORGE_URL APP_REPO PO_TOKEN; do
  tool_without "$missing" po-ask-owner F02 "Title"
  expect_status 2
done
if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
[ ! -e "$JOURNAL/events.jsonl" ] || fail "an event was written"
end

begin "a forge failure while creating fails with an error event"
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":9,"name":"needs-owner"}]'
export STUB_API_FAIL_ON="POST /repos/ownerone/app/issues"
tool "body" po-ask-owner F02 "Title"
unset STUB_API_FAIL_ON
expect_status 1
expect_event '.tool == "po-ask-owner" and .result == "error"'
end

begin "without the label needs-owner no issue is created"
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":4,"name":"bug"}]'
tool "body" po-ask-owner F02 "Title"
expect_status 1
if grep -q '^curl POST' "$STUB_LOG"; then fail "an issue was created"; fi
expect_event '.tool == "po-ask-owner" and .result == "error"'
end

begin "the token is never journaled"
answer "POST /repos/ownerone/app/issues" '{"number":31}'
answer "GET /repos/ownerone/app/labels?limit=50&page=1" '[{"id":9,"name":"needs-owner"}]'
tool "body" po-ask-owner F02 "Title"
if grep -q tok-po-secret "$JOURNAL/events.jsonl"; then fail "token in the journal"; fi
end

echo "count_agent_error"

thread() {
  local file=$1
  shift
  local entries=() login body at
  while [ "$#" -ge 3 ]; do
    login=$1 body=$2 at=$3
    shift 3
    entries+=("$(jq -cn --arg login "$login" --arg body "$body" --arg at "$at" '{author: {login: $login}, body: $body, createdAt: $at}')")
  done
  printf '%s\n' ${entries[@]+"${entries[@]}"} | jq -cs '{comments: .}' > "$CASE_DIR/$file"
}

agent_error() {
  local files=() file
  for file in "$@"; do
    files+=("\"\$(cat '$CASE_DIR/$file')\"")
  done
  counted "count_agent_error 4 ${files[*]}"
}

AFTER=2026-12-01T11:00:00Z

begin "every agent-failure comment the core writes is an agent error after the latest approve"
for kind in spec-failed review-failed gate-review-failed empty unchanged fixed finished; do
  rm -f "$JOURNAL/events.jsonl"
  approval 4 F01 5
  body=$(core_comment "$kind")
  [ -n "$body" ] || fail "the core wrote no $kind comment"
  thread pr factory "$body" "$AFTER"
  agent_error pr
  [ "$STATUS" -eq 0 ] || fail "$kind is not an agent error (exit $STATUS)"
done
end

begin "the same comment by another author is not an agent error"
approval 4 F01 5
thread pr po "$(core_comment empty)" "$AFTER"
agent_error pr
expect_status 1
end

begin "a review finding that quotes the words is not an agent error"
approval 4 F01 5
findings=$(jq -cn --arg what "The agent's run ended with an error (token, usage limit, time limit or the agent itself); the run's log has the reason." \
  '{summary: "the run ended with an error", findings: [{severity: "major", rule: "correctness", file: "a.ts", line: 1, what: $what, why: "run ended with an error; the reviewer could not be run"}]}')
thread pr factory "$(core_comment review-findings "$findings")" "$AFTER"
agent_error pr
expect_status 1
thread pr factory "Round 1: run ended with an error. The spec agent's run failed. The reviewer could not be run." "$AFTER"
agent_error pr
expect_status 1
end

begin "a marker from before the latest approve does not excuse the next build"
approval 4 F01 5
approval 4 F01 30
thread pr factory "$(core_comment empty)" 2026-12-01T10:20:00Z
thread issue factory "$(core_comment spec-failed)" 2026-12-01T10:29:59Z
agent_error pr issue
expect_status 1
end

begin "only the latest bot comment of a thread counts"
approval 4 F01 5
thread pr factory "$(core_comment fixed)" "$AFTER" factory "Round 2 · CI green · critical 0 · major 0 → pass" 2026-12-01T11:05:00Z po "note" 2026-12-01T11:10:00Z
agent_error pr
expect_status 1
thread pr factory "Round 1 → fix" "$AFTER" factory "$(core_comment fixed)" 2026-12-01T11:05:00Z po "note" 2026-12-01T11:10:00Z
agent_error pr
expect_status 0
end

begin "a failure on the pull request counts when a later bot comment is on the issue"
approval 4 F01 5
thread pr factory "$(core_comment unchanged)" "$AFTER"
thread issue factory "**Fix agent:** pull request #5 was not fixed: the agent committed nothing. It is marked \`needs-human\`." 2026-12-01T11:00:01Z
agent_error pr issue
expect_status 0
end

begin "the review gate's comment after a failed review counts"
approval 4 F01 5
thread pr factory "$(core_comment review-failed)" "$AFTER" factory "$(core_comment gate-review-failed)" 2026-12-01T11:00:01Z
thread issue factory "**Review gate:** pull request #5 needs you ($(core_comment gate-review-failed)). The factory does nothing more on it." 2026-12-01T11:00:02Z
agent_error pr
expect_status 0
agent_error issue
expect_status 0
end

begin "without an approve, every bot comment is after it"
thread issue factory "$(core_comment spec-failed)" 2026-01-01T00:00:00Z
agent_error issue
expect_status 0
end

begin "times are compared as instants; a comment without a readable time never counts"
approval 4 F01 5
thread pr factory "$(core_comment empty)" 2026-12-01T11:00:00+02:00
agent_error pr
expect_status 1
thread pr factory "$(core_comment empty)" 2026-12-01T12:30:00+02:00
agent_error pr
expect_status 0
thread pr factory "$(core_comment empty)" "yesterday"
agent_error pr
expect_status 1
end

begin "unreadable events or a bad issue fail with 2"
approval 4 F01 5
echo 'not json' >> "$JOURNAL/events.jsonl"
thread pr factory "$(core_comment empty)" "$AFTER"
agent_error pr
expect_status 2
counted "count_agent_error x '{}'"
expect_status 2
end

echo "count_open"

begin "no events: no build is open"
counted "count_open"
expect_status 0
expect_output 0
end

begin "an approval without an outcome is open"
approval 7 F01 1
counted "count_open"
expect_output 1
end

begin "an approval with an outcome is closed"
approval 7 F01 1
outcome 7 merged 2
counted "count_open"
expect_output 0
end

begin "only the issues without an outcome are counted"
approval 7 F01 1
approval 8 F01 2
approval 9 F02 3
outcome 8 failed 4
counted "count_open"
expect_output 2
end

begin "a new approval after an agent error opens the issue again"
approval 7 F01 1
outcome 7 agent-error 2
approval 7 F01 3
counted "count_open"
expect_output 1
end

begin "a refused approval is not open"
refused_approval 7 F01 1
counted "count_open"
expect_output 0
end

begin "the outcome of another issue does not close it"
approval 7 F01 1
outcome 8 merged 2
counted "count_open"
expect_output 1
end

finish
