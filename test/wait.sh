#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

TOOL_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret)
ISSUES="GET /repos/ownerone/app/issues?state=all&type=issues&labels=&limit=50&page=1"
PRS="GET /repos/ownerone/app/pulls?state=open&limit=50&page=1"
OWNERS="GET /repos/ownerone/app/issues?state=all&type=issues&labels=needs-owner&limit=50&page=1"
MARKER=$(core_comment review-failed)
FINISHED_FAILURE=$(core_comment finished)
EMPTY_FAILURE=$(core_comment empty)

wait_tool() {
  OUTPUT=$(env "${TOOL_ENV[@]}" STATE="$STATE" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" "$@" 2>&1)
  STATUS=$?
}

wait_case() {
  begin "$1"
  STATE="$CASE_DIR/state"
  mkdir -p "$STATE"
  SNAPSHOT="$STATE/wait-snapshot.json"
}

seed() {
  printf '%s\n' "$1" > "$SNAPSHOT"
}

issue() {
  jq -cn --argjson number "$1" --arg state "$2" --argjson labels "$3" --arg login "$4" --arg body "$5" --argjson comments "${6:-0}" \
    '{number: $number, state: $state, title: "T", body: $body, comments: $comments, labels: ($labels | map({name: .})), user: {login: $login}}'
}

pull() {
  jq -cn --argjson number "$1" --argjson labels "$2" --arg login "$3" --arg body "$4" --argjson comments "${5:-0}" \
    '{number: $number, state: "open", title: "P", body: $body, comments: $comments, labels: ($labels | map({name: .})), user: {login: $login}}'
}

list() {
  printf '%s\n' "$@" | jq -cs '.'
}

comments_of() {
  local login=$1
  shift
  local body entries=()
  for body in "$@"; do
    entries+=("$(jq -cn --arg login "$login" --arg body "$body" '{user: {login: $login}, body: $body, created_at: "2026-12-02T00:00:00Z"}')")
  done
  printf '%s\n' "${entries[@]}" | jq -cs '.'
}

approved() {
  jq -cn --argjson issue "$1" '{at: "2026-12-01T09:59:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: $issue, feature: "F03"}' >> "$JOURNAL/events.jsonl"
}

pr_state() {
  jq -cn --arg state "$2" --argjson merged "$3" --arg body "$4" \
    '{number: '"$1"', title: "P", body: $body, labels: [], state: $state, merged: $merged, user: {login: "factory"},
      head: {sha: "a", ref: "factory/4", repo: {full_name: "ownerone/app"}}, base: {ref: "main", repo: {full_name: "ownerone/app"}}, mergeable: true,
      created_at: "2026-01-01T00:00:00Z", merged_at: null}'
}

base_snapshot() {
  jq -cn '{issues: {"4": {labels: ["approved"], state: "open", comments: 0}}, prs: {}, owner: {}}'
}

pr_snapshot() {
  jq -cn '{issues: {"4": {labels: ["approved"], state: "open", comments: 0}}, prs: {"5": {issue: 4, labels: ["factory"], comments: 0}}, owner: {}}'
}

echo "po-wait"

wait_case "the first call only records the snapshot and reports nothing"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory"]' factory 'Closes #4')")"
answer "$OWNERS" "$(list "$(issue 2 open '["needs-owner"]' ownerone '' 0)")"
wait_tool
expect_status 0
expect_output "pending"
expect_event '.tool == "po-wait" and .result == "pending"'
[ -f "$SNAPSHOT" ] || fail "no snapshot was written"
jq -e '.issues["4"].state == "open" and .prs["5"].issue == 4 and .owner["2"].state == "open"' "$SNAPSHOT" > /dev/null || fail "snapshot lacks the items"
grep -qF "labels=&limit=50" "$STUB_LOG" || fail "the empty label was not a plain list call"
[ "$(find "$STATE" -type f | wc -l | tr -d ' ')" -eq 1 ] || fail "a temporary file was left behind"
end

wait_case "po-wait runs itself once under timeout 570, so it returns before Bash's 600 seconds"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
wait_tool
expect_status 0
expect_output "pending"
OUTPUT=$(grep -A1 '^timeout ' "$STUB_LOG")
expect_output "timeout 570 $BASH -p $ROOT/bin/po-wait --under-timeout"
[ "$(grep -c '^timeout ' "$STUB_LOG")" = 1 ] || fail "not exactly one timeout"
end

wait_case "an argument that only looks like the sentinel is an argument, not a way around the timeout"
wait_tool --under-timeout
expect_status 2
expect_output_has "usage: po-wait"
[ "$(grep -c '^timeout 570 ' "$STUB_LOG")" = 1 ] || fail "po-wait did not run under the timeout"
end

wait_case "a po-wait cut by the timeout exits 124 and changes no snapshot and no event"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 1)")"
OUTPUT=$(env "${TOOL_ENV[@]}" STATE="$STATE" STUB_TIMEOUT_EXPIRE_ON="bin/po-wait" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" 2>&1)
STATUS=$?
expect_status 124
[ "$(cat "$SNAPSHOT")" = "$(base_snapshot)" ] || fail "the snapshot changed"
[ ! -s "$JOURNAL/events.jsonl" ] || fail "an event was written"
if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
end

wait_case "a second call with nothing changed reports nothing"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
wait_tool
expect_output "pending"
expect_event '.tool == "po-wait" and .result == "pending"'
end

wait_case "a spec-ready label on an issue is reported once"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 1)")"
wait_tool
expect_status 0
expect_output "issue 4 spec-ready"
expect_event '.tool == "po-wait" and .result == "changes" and .count == 1'
wait_tool
expect_output "pending"
end

wait_case "a needs-info label on an issue is reported as a question"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["needs-info"]' factory '' 1)")"
wait_tool
expect_output "issue 4 question"
end

wait_case "a new logwatch issue is reported as new-error; another new issue is not"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)" "$(issue 9 open '[]' factory 'Source: logwatch
fingerprint abc' 0)" "$(issue 10 open '[]' ownerone 'plain' 0)")"
wait_tool
expect_output "issue 9 new-error"
end

wait_case "issues by other authors and closed issues are not watched"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 closed '["spec-ready"]' ownerone '' 0)" "$(issue 11 open '["spec-ready"]' stranger '' 0)")"
wait_tool
expect_output "pending"
end

wait_case "needs-human on an issue is reported as needs-human when the bot left no marker"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["needs-human"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["needs-human"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'plain note')"
wait_tool
expect_output "issue 4 needs-human"
end

wait_case "needs-human with a bot marker is reported as agent-error and recorded once"
seed "$(base_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["needs-human"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["needs-human"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory "$MARKER")"
wait_tool
expect_output "issue 4 agent-error"
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
wait_tool
expect_output "pending"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 1 ] || fail "the outcome was written more than once"
end

wait_case "a marker in a comment by someone other than the bot does not count"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["needs-human"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["needs-human"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of ownerone "$MARKER")"
wait_tool
expect_output "issue 4 needs-human"
end

wait_case "a marker that is not in the latest bot comment does not count"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["needs-human"]' ownerone '' 2)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["needs-human"]' ownerone '' 2)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory "$MARKER" 'fixed and rerun')"
wait_tool
expect_output "issue 4 needs-human"
end

wait_case "a new bot comment on a watched issue with no label change is a factory-comment"
seed "$(jq -cn '{issues: {"4": {labels: ["spec-ready"], state: "open", comments: 1}}, prs: {}, owner: {}}')"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 3)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["spec-ready"]' ownerone '' 3)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(jq -cs 'add' <(comments_of factory 'first spec') <(comments_of ownerone 'change the chart') <(comments_of factory 'second spec'))"
wait_tool
expect_status 0
expect_output "issue 4 factory-comment"
wait_tool
expect_output "pending"
end

wait_case "a new comment only by the PO or a stranger is not reported"
seed "$(jq -cn '{issues: {"4": {labels: ["spec-ready"], state: "open", comments: 1}}, prs: {}, owner: {}}')"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 3)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["spec-ready"]' ownerone '' 3)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(jq -cs 'add' <(comments_of factory 'first spec') <(comments_of ownerone 'change the chart') <(comments_of stranger 'noise'))"
wait_tool
expect_output "pending"
end

wait_case "a bot comment that comes with a label line adds no factory-comment"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved","needs-info"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved","needs-info"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'questions')"
wait_tool
expect_output "issue 4 question"
end

wait_case "a new bot comment on a watched pull request is a factory-comment with its issue"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory"]' factory 'Closes #4' 2)")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["factory"]' factory '' 2)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory 'review' 'gate')"
wait_tool
expect_output "pr 5 (issue 4) factory-comment"
end

wait_case "an issue's factory-comment is left out when a line of its pull request is printed"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 1)")"
answer "$PRS" "$(list "$(pull 5 '["factory","review-passed"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'ready for you')"
wait_tool
expect_output "pr 5 (issue 4) review-passed"
end

wait_case "bot comments on an issue and its pull request in one poll print only the pull request's line"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 1)")"
answer "$PRS" "$(list "$(pull 5 '["factory"]' factory 'Closes #4' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'pull request #5 holds the change')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["factory"]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory 'review')"
wait_tool
expect_output "pr 5 (issue 4) factory-comment"
end

wait_case "a refusal comment on an approved issue is a factory-comment"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'Waiting: 2 factory pull requests are open')"
wait_tool
expect_output "issue 4 factory-comment"
end

wait_case "a review-passed label on a pull request is reported with its issue"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","review-passed"]' factory 'Closes #4')")"
wait_tool
expect_output "pr 5 (issue 4) review-passed"
end

wait_case "a pull request of a seen issue by another author is watched"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["review-passed"]' stranger 'Closes #4')")"
wait_tool
expect_output "pr 5 (issue 4) review-passed"
end

wait_case "agent-error words in a bot comment that is not the core's failure sentence do not count"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","needs-human"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["needs-human"]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory 'What: the job run ended with an error and the reviewer could not be run')"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 0)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" '[]'
wait_tool
expect_output "pr 5 (issue 4) needs-human"
end

wait_case "a failure marker from before the latest approve does not excuse the build"
seed "$(pr_snapshot)"
jq -cn '{at: "2026-12-03T00:00:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: 4, feature: "F03"}' >> "$JOURNAL/events.jsonl"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","needs-human"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["needs-human"]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$MARKER")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 0)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory "$EMPTY_FAILURE")"
wait_tool
expect_output "pr 5 (issue 4) needs-human"
end

wait_case "needs-human on a pull request with a marker is agent-error and records the outcome"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","needs-human"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["needs-human"]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$MARKER")"
wait_tool
expect_output "pr 5 (issue 4) agent-error"
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
end

wait_case "needs-human on a pull request without a marker is needs-human"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","needs-human"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["needs-human"]' factory '' 0)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" '[]'
wait_tool
expect_output "pr 5 (issue 4) needs-human"
end

CONFLICT_TEXT=$(grep -o 'Closed: in conflict with [^"]*' "$CORE/factory/queue/conflicts.sh" | head -n 1)
CONFLICT_TEXT=${CONFLICT_TEXT//\\/}

wait_case "a pull request the factory closed for a conflict is rebuilding and records no outcome"
[[ $CONFLICT_TEXT == "Closed: in conflict with "* ]] || fail "the core's conflict text was not found"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved","queued"]' ownerone '' 1)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 2)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$MARKER" "$CONFLICT_TEXT")"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory 'Waiting: 2 factory pull requests are open.')"
wait_tool
expect_status 0
expect_output "pr 5 (issue 4) rebuilding"
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "an outcome was recorded"; fi
end

wait_case "after a conflict rebuild the build stays open and the new pull request is followed"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$CONFLICT_TEXT")"
wait_tool
expect_output "pr 5 (issue 4) rebuilding"
answer "$PRS" "$(list "$(pull 6 '["factory","review-passed"]' factory 'Closes #4')")"
wait_tool
expect_output "pr 6 (issue 4) review-passed"
run_script ". '$ROOT/bin/count.sh'; count_pending 4"
expect_output "true"
end

wait_case "a conflict text that is not the bot's latest comment does not make a rebuild"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 2)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$CONFLICT_TEXT" 'Scrapped by the review gate; the branch is deleted.')"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" '[]'
wait_tool
expect_output "pr 5 (issue 4) scrapped"
end

wait_case "a pull request closed without a merge is scrapped and records failed"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 0)"
wait_tool
expect_output "pr 5 (issue 4) scrapped"
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4 and .why == "scrapped"'
wait_tool
expect_output "pending"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 1 ] || fail "the scrap was counted twice"
end

wait_case "needs-human on a pull request whose issue's latest bot comment holds a marker is agent-error"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","needs-human"]' factory 'Closes #4')")"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 open '["needs-human"]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory 'Fix agent: committed nothing.')"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory "$FINISHED_FAILURE")"
wait_tool
expect_output "pr 5 (issue 4) agent-error"
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
end

wait_case "a pull request the factory closed after an agent error is agent-error, not scrapped"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 0)"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["approved"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/4/comments?limit=50&page=1" "$(comments_of factory "$EMPTY_FAILURE")"
wait_tool
expect_output "pr 5 (issue 4) agent-error"
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
if grep -q '"result":"failed"' "$JOURNAL/events.jsonl"; then fail "recorded as failed"; fi
end

wait_case "a closed pull request whose own latest bot comment holds a marker is agent-error"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 1)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(comments_of factory "$MARKER")"
wait_tool
expect_output "pr 5 (issue 4) agent-error"
end

wait_case "a pull request closed by po-close is not reported as scrapped"
seed "$(pr_snapshot)"
approved 4
jq -cn '{at: "2026-12-01T10:30:00Z", tool: "po-close", result: "ok", seconds: 1, pr: 5, issue: 4}' >> "$JOURNAL/events.jsonl"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 0)"
wait_tool
expect_output "pending"
jq -e '.prs == {}' "$SNAPSHOT" > /dev/null || fail "the closed pull request stayed in the snapshot"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 0 ] || fail "an outcome was written"
end

wait_case "a merged pull request is dropped without a report"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed true 'Closes #4')"
wait_tool
expect_output "pending"
jq -e '.prs == {}' "$SNAPSHOT" > /dev/null || fail "the merged pull request stayed in the snapshot"
end

wait_case "a comment by the owner on a needs-owner issue is reported on one line, cut to 300 characters"
seed "$(jq -cn '{issues: {}, prs: {}, owner: {"2": {state: "open", comments: 0}}}')"
long=$(printf 'x%.0s' {1..400})
answer "$OWNERS" "$(list "$(issue 2 open '["needs-owner"]' ownerone '' 2)")"
answer "GET /repos/ownerone/app/issues/2" "$(issue 2 open '["needs-owner"]' ownerone '' 2)"
answer "GET /repos/ownerone/app/issues/2/comments?limit=50&page=1" "$(comments_of ownerone "$(printf 'first\tline\nsecond %s' "$long")")"
wait_tool
expect_status 0
expected="owner 2 comment: first line second $(printf 'x%.0s' {1..282})"
expect_output "$expected"
[ "${#OUTPUT}" -eq $((${#expected})) ] || fail "the line was not cut at 300 characters of text"
end

wait_case "a comment by someone other than the owner is ignored; only new comments are read"
seed "$(jq -cn '{issues: {}, prs: {}, owner: {"2": {state: "open", comments: 1}}}')"
answer "$OWNERS" "$(list "$(issue 2 open '["needs-owner"]' ownerone '' 3)")"
answer "GET /repos/ownerone/app/issues/2" "$(issue 2 open '["needs-owner"]' ownerone '' 3)"
answer "GET /repos/ownerone/app/issues/2/comments?limit=50&page=1" "$(jq -cs '.[0] + .[1] + .[2]' <(comments_of ownerone 'old answer') <(comments_of stranger 'noise') <(comments_of ownerone 'new answer'))"
wait_tool
expect_output "owner 2 comment: new answer"
end

wait_case "a comment only by a stranger prints nothing"
seed "$(jq -cn '{issues: {}, prs: {}, owner: {"2": {state: "open", comments: 0}}}')"
answer "$OWNERS" "$(list "$(issue 2 open '["needs-owner"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/2" "$(issue 2 open '["needs-owner"]' ownerone '' 1)"
answer "GET /repos/ownerone/app/issues/2/comments?limit=50&page=1" "$(comments_of stranger 'noise')"
wait_tool
expect_output "pending"
end

wait_case "a question for the owner is not watched as an app issue"
seed "$(jq -cn '{issues: {}, prs: {}, owner: {"2": {state: "open", comments: 0}}}')"
answer "$ISSUES" "$(list "$(issue 2 open '["needs-owner","needs-human"]' ownerone '' 0)")"
answer "$OWNERS" "$(list "$(issue 2 open '["needs-owner"]' ownerone '' 0)")"
wait_tool
expect_output "pending"
jq -e '.issues == {}' "$SNAPSHOT" > /dev/null || fail "the question is in the snapshot as an app issue"
end

wait_case "a needs-owner issue that is closed is reported once"
seed "$(jq -cn '{issues: {}, prs: {}, owner: {"2": {state: "open", comments: 0}}}')"
answer "$OWNERS" "$(list "$(issue 2 closed '["needs-owner"]' ownerone '' 0)")"
wait_tool
expect_output "owner 2 closed"
wait_tool
expect_output "pending"
end

wait_case "several changes print one line each and one event counts them"
seed "$(pr_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 0)")"
answer "$PRS" "$(list "$(pull 5 '["factory","review-passed"]' factory 'Closes #4')")"
answer "$OWNERS" "$(list "$(issue 2 closed '["needs-owner"]' ownerone '' 0)")"
wait_tool
expect_status 0
expect_output "issue 4 spec-ready
pr 5 (issue 4) review-passed
owner 2 closed"
expect_event '.tool == "po-wait" and .result == "changes" and .count == 3'
[ "$(grep -c '"tool":"po-wait"' "$JOURNAL/events.jsonl")" -eq 1 ] || fail "more than one event"
end

wait_case "nothing at first and a change later is reported by the same call"
seed "$(base_snapshot)"
export LOOP_WAIT_LIMIT=5
answer_seq "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 0)")"
wait_tool
expect_output "issue 4 spec-ready"
end

wait_case "a forge error for the whole wait leaves the snapshot unchanged, exits 1 and writes an error event"
seed "$(base_snapshot)"
before=$(cat "$SNAPSHOT")
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 0)")"
export STUB_API_FAIL_ON='GET /repos/ownerone/app/pulls?*'
wait_tool
expect_status 1
expect_output "po-wait: the forge was unreachable for the whole wait"
expect_event '.tool == "po-wait" and .result == "error"'
[ "$(cat "$SNAPSHOT")" = "$before" ] || fail "the snapshot changed"
end

wait_case "a very large issue list is not passed to jq as an argument and still reports its change"
seed "$(base_snapshot)"
mkdir -p "$CASE_DIR/guard"
REAL_JQ=$(command -v jq)
cat > "$CASE_DIR/guard/jq" <<GUARD
#!/usr/bin/env bash
for argument in "\$@"; do
  if [ "\${#argument}" -gt 131072 ]; then
    echo "jq: argument too long" >&2
    exit 99
  fi
done
exec "$REAL_JQ" "\$@"
GUARD
chmod +x "$CASE_DIR/guard/jq"
head -c 250000 /dev/zero | tr '\0' y > "$CASE_DIR/huge-body"
jq -cn --rawfile body "$CASE_DIR/huge-body" \
  '[{number: 4, state: "open", title: "T", body: $body, comments: 0, labels: [{name: "spec-ready"}], user: {login: "ownerone"}}]' > "$CASE_DIR/huge-issues"
cp "$CASE_DIR/huge-issues" "$STUB_API_DIR/$(printf '%s' "$ISSUES" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-200)"
OUTPUT=$(env "${TOOL_ENV[@]}" STATE="$STATE" PATH="$CASE_DIR/guard:$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" 2>&1)
STATUS=$?
expect_status 0
expect_output "issue 4 spec-ready"
end

wait_case "a pull request closed with a comment by the PO and no po-close event yet is not scrapped"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 0)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(jq -cs 'add' <(comments_of factory 'bot note') <(comments_of ownerone 'closing: wrong approach'))"
wait_tool
expect_output "pending"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 0 ] || fail "an outcome was written"
jq -e '.prs == {}' "$SNAPSHOT" > /dev/null || fail "the closed pull request stayed in the snapshot"
end

wait_case "a PO comment older than the latest bot comment does not hide a scrap"
seed "$(pr_snapshot)"
approved 4
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
answer "$PRS" '[]'
answer "GET /repos/ownerone/app/pulls/5" "$(pr_state 5 closed false 'Closes #4')"
answer "GET /repos/ownerone/app/issues/5" "$(issue 5 closed '[]' factory '' 0)"
answer "GET /repos/ownerone/app/issues/5/comments?limit=50&page=1" "$(jq -cs 'add' <(comments_of ownerone 'hello') <(comments_of factory 'scrapped by the factory'))"
wait_tool
expect_output "pr 5 (issue 4) scrapped"
end

wait_case "an unreadable snapshot is noted and recorded again"
printf 'not json' > "$SNAPSHOT"
answer "$ISSUES" "$(list "$(issue 4 open '["approved"]' ownerone '' 0)")"
wait_tool
expect_output_has "po-wait: the snapshot is unreadable; recording it again"
expect_output_has "pending"
jq -e '.issues["4"]' "$SNAPSHOT" > /dev/null || fail "the snapshot was not recorded"
end

wait_case "a forge error in a comment read changes nothing and no outcome is written"
seed "$(base_snapshot)"
approved 4
before=$(cat "$SNAPSHOT")
answer "$ISSUES" "$(list "$(issue 4 open '["needs-human"]' ownerone '' 1)")"
answer "GET /repos/ownerone/app/issues/4" "$(issue 4 open '["needs-human"]' ownerone '' 1)"
export STUB_API_FAIL_ON='GET /repos/ownerone/app/issues/4/comments*'
wait_tool
expect_status 1
[ "$(cat "$SNAPSHOT")" = "$before" ] || fail "the snapshot changed"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 0 ] || fail "an outcome was written"
end

wait_case "a missing variable or an argument is refused"
OUTPUT=$(env FORGE_URL=https://forge.test PO_TOKEN=tok STATE="$STATE" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" 2>&1)
STATUS=$?
expect_status 2
wait_tool extra
expect_status 2
if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
end

wait_case "the token is never printed"
seed "$(base_snapshot)"
answer "$ISSUES" "$(list "$(issue 4 open '["spec-ready"]' ownerone '' 0)")"
wait_tool
if grep -q 'tok-po-secret' <<< "$OUTPUT"; then fail "the token was printed"; fi
if grep -q 'tok-po-secret' "$JOURNAL/events.jsonl"; then fail "the token was journaled"; fi
end

finish
