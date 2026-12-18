#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

TOOL_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret)
HEAD_SHA=$(printf 'a%.0s' {1..40})
OTHER_SHA=$(printf 'c%.0s' {1..40})
MERGE_SHA=$(printf 'd%.0s' {1..40})
LATER_SHA=$(printf 'e%.0s' {1..40})
TICK='`'
PASSING="**Review of ${TICK}aaaaaaa${TICK}:** No critical or major findings."
PR_PATH="GET /repos/ownerone/app/pulls/5"
PR_COMMENTS="GET /repos/ownerone/app/issues/5/comments?limit=50&page=1"
ISSUE_COMMENTS="GET /repos/ownerone/app/issues/4/comments?limit=50&page=1"

tool() {
  local stdin=$1 name=$2
  shift 2
  OUTPUT=$(printf '%s' "$stdin" | env "${TOOL_ENV[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

tool_without() {
  local missing=$1 name=$2 entry kept=()
  shift 2
  for entry in "${TOOL_ENV[@]}"; do
    [ "${entry%%=*}" = "$missing" ] || kept+=("$entry")
  done
  OUTPUT=$(printf '' | env "${kept[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

no_forge_calls() {
  if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
}

pr_json() {
  local state=$1 labels=$2 head=$3 body=$4 merged=${5:-false} merge_sha=${6:-null}
  jq -cn --arg state "$state" --argjson labels "$labels" --arg head "$head" --arg body "$body" \
    --argjson merged "$merged" --argjson merge_sha "$merge_sha" \
    '{number: 5, title: "T", body: $body, html_url: "https://forge.test/ownerone/app/pulls/5",
      labels: ($labels | map({name: .})), state: $state, merged: $merged, merge_commit_sha: $merge_sha,
      user: {login: "factory"}, head: {sha: $head, ref: "factory/4", repo: {full_name: "ownerone/app"}},
      base: {ref: "main", repo: {full_name: "ownerone/app"}}, mergeable: true,
      created_at: "2026-01-01T00:00:00Z", merged_at: null}'
}

comment_list() {
  local body result=()
  for body in "$@"; do
    result+=("$(jq -cn --arg body "$body" '{user: {login: "factory"}, body: $body, created_at: "2026-12-01T12:00:00Z"}')")
  done
  printf '%s\n' "${result[@]}" | jq -cs '.'
}

comment_by() {
  jq -cn --arg login "$1" --arg body "$2" --arg at "${3:-2026-12-01T12:00:00Z}" '{user: {login: $login}, body: $body, created_at: $at}'
}

passing_with_marker() {
  printf '<!-- factory-review -->\n%s\n\nsummary\n' "$PASSING"
}

stub_issue_reads() {
  answer "GET /repos/ownerone/app/issues/5" '{"number":5,"title":"T","body":"","html_url":"https://forge.test/ownerone/app/pulls/5","labels":[],"state":"open","user":{"login":"factory"},"created_at":"2026-01-01T00:00:00Z"}'
  answer "GET /repos/ownerone/app/issues/4" '{"number":4,"title":"I","body":"","html_url":"https://forge.test/ownerone/app/issues/4","labels":[],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
}

mergeable_pr() {
  stub_issue_reads
  answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'Closes #4')" \
    "$(pr_json closed '["review-passed"]' "$HEAD_SHA" 'Closes #4' true "\"$MERGE_SHA\"")"
  answer "$PR_COMMENTS" "$(comment_list "$(passing_with_marker)")"
  answer "$ISSUE_COMMENTS" '[]'
  answer "POST /repos/ownerone/app/pulls/5/merge" ''
  loop_event_for_issue
}

loop_event_for_issue() {
  jq -cn '{at: "2026-12-01T09:59:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: 4, feature: "F03"}' >> "$JOURNAL/events.jsonl"
  jq -cn '{at: "2026-12-01T10:00:00Z", tool: "po-issue-open", result: "ok", seconds: 1, issue: 4, feature: "F03"}' >> "$JOURNAL/events.jsonl"
}

echo "po-merge"

begin "a reviewed head is merged at that head; the merge commit is printed and recorded"
mergeable_pr
tool "" po-merge 5
expect_status 0
expect_output "$MERGE_SHA"
grep -qF "curl POST /repos/ownerone/app/pulls/5/merge {\"Do\":\"merge\",\"head_commit_id\":\"$HEAD_SHA\"" "$STUB_LOG" || fail "merge did not send the head sha seen"
expect_event '.tool == "po-merge" and .result == "ok" and .pr == 5 and .issue == 4 and .feature == "F03" and .sha == "'"$MERGE_SHA"'"'
end

begin "a pull request without review-passed is refused and not merged"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '[]' "$HEAD_SHA" 'Closes #4')"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
expect_event '.tool == "po-merge" and .result == "refused" and .pr == 5'
end

begin "a pull request that is not open is refused"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json closed '["review-passed"]' "$HEAD_SHA" 'Closes #4')"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "the last review naming another head than the current one is refused"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$OTHER_SHA" 'Closes #4')"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
expect_event '.tool == "po-merge" and .result == "refused"'
end

begin "only the latest review comment counts: an older pass does not cover a later finding"
mergeable_pr
answer "$PR_COMMENTS" "$(comment_list "$(passing_with_marker)" "$(printf '<!-- factory-review -->\n**Review of %saaaaaaa%s:** 1 critical, 0 major.\n' "$TICK" "$TICK")")"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a latest review that did not run or could not be read is refused"
mergeable_pr
answer "$PR_COMMENTS" "$(comment_list "$(passing_with_marker)" "**Review of ${TICK}aaaaaaa${TICK} did not run:** the reviewer could not be run.")"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a later comment that is not a review does not hide the passing review"
mergeable_pr
answer "$PR_COMMENTS" "$(comment_list "$(passing_with_marker)" 'looks fine')"
tool "" po-merge 5
expect_status 0
expect_output "$MERGE_SHA"
end

begin "a review without the marker line is read too"
mergeable_pr
answer "$PR_COMMENTS" "$(comment_list "$PASSING")"
tool "" po-merge 5
expect_status 0
end

begin "a passing review line written by po is not a review when the bot's review does not pass"
mergeable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "<!-- factory-review -->
**Review of ${TICK}aaaaaaa${TICK}:** 1 critical, 0 major.")
$(comment_by po "$PASSING")")"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a passing line from the owner with no bot review is refused"
mergeable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by ownerone "$PASSING")")"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a bot pass followed by a fake later pass from po: the bot's verdict decides"
mergeable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(passing_with_marker)")
$(comment_by po "**Review of ${TICK}${OTHER_SHA:0:7}${TICK}:** No critical or major findings.")")"
tool "" po-merge 5
expect_status 0
expect_output "$MERGE_SHA"
end

begin "a bot review naming an old head is refused even when po wrote a pass for the current head"
mergeable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "**Review of ${TICK}${OTHER_SHA:0:7}${TICK}:** No critical or major findings.")
$(comment_by po "$PASSING")")"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "no review comment at all is refused"
mergeable_pr
answer "$PR_COMMENTS" '[]'
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a pull request that closes no issue is refused"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'no reference')"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "a refused merge from the forge fails with an error event"
mergeable_pr
export STUB_API_FAIL_ON="POST /repos/ownerone/app/pulls/5/merge"
tool "" po-merge 5
expect_status 1
expect_event '.tool == "po-merge" and .result == "error" and .pr == 5'
end

begin "a forge failure while reading fails with an error event and no merge"
mergeable_pr
export STUB_API_FAIL_ON="GET /repos/ownerone/app/pulls/5"
tool "" po-merge 5
expect_status 1
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
expect_event '.tool == "po-merge" and .result == "error"'
end

begin "a merge commit the forge does not report fails with an error event"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'Closes #4')" \
  "$(pr_json closed '["review-passed"]' "$HEAD_SHA" 'Closes #4' true null)"
tool "" po-merge 5
expect_status 1
expect_event '.tool == "po-merge" and .result == "error"'
end

begin "a read-back that fails twice is retried and then succeeds"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'Closes #4')" \
  "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4' true null)" \
  "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4' true null)" \
  "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4' true "\"$MERGE_SHA\"")"
tool "" po-merge 5
expect_status 0
expect_output "$MERGE_SHA"
end

begin "a read-back that never gives a merge commit fails with an error event that says it was merged"
mergeable_pr
answer_seq "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'Closes #4')" \
  "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4' true null)"
tool "" po-merge 5
expect_status 1
expect_output_has "was merged"
expect_event '.tool == "po-merge" and .result == "error" and .pr == 5 and .merged == true'
[ "$(grep -c '^curl GET /repos/ownerone/app/pulls/5$' "$STUB_LOG")" = 4 ] || fail "expected 1 read and 3 read-backs"
end

begin "an issue with no feature in the journal is refused and not merged"
mergeable_pr
: > "$JOURNAL/events.jsonl"
tool "" po-merge 5
expect_status 3
expect_no_log "POST /repos/ownerone/app/pulls/5/merge"
end

begin "bad pull request numbers and missing arguments are refused with no forge call"
tool "" po-merge x
expect_status 2
tool "" po-merge 0
expect_status 2
tool "" po-merge
expect_status 2
no_forge_calls
end

begin "a missing environment variable is refused with no forge call"
tool_without PO_TOKEN po-merge 5
expect_status 2
tool_without APP_REPO po-merge 5
expect_status 2
tool_without FORGE_URL po-merge 5
expect_status 2
no_forge_calls
end

begin "the token is never printed or written to the journal"
mergeable_pr
tool "" po-merge 5
if grep -q 'tok-po-secret' <<< "$OUTPUT"; then fail "token printed"; fi
if grep -q 'tok-po-secret' "$JOURNAL/events.jsonl"; then fail "token in the journal"; fi
end

echo "po-close"

closable_pr() {
  stub_issue_reads
  answer "$PR_PATH" "$(pr_json open '["review-passed"]' "$HEAD_SHA" 'Closes #4')"
  answer "$PR_COMMENTS" "$(comment_list "$(passing_with_marker)")"
  answer "$ISSUE_COMMENTS" '[]'
  answer "POST /repos/ownerone/app/issues/5/comments" '{}'
  answer "PATCH /repos/ownerone/app/pulls/5" '{}'
  loop_event_for_issue
}

begin "it comments the reason, closes the pull request and records a failed outcome"
closable_pr
tool "The reviewer found a critical defect" po-close 5
expect_status 0
grep -qF 'curl POST /repos/ownerone/app/issues/5/comments' "$STUB_LOG" || fail "no comment"
grep -F 'curl POST /repos/ownerone/app/issues/5/comments' "$STUB_LOG" | grep -qF 'The reviewer found a critical defect' || fail "reason not in the comment"
grep -qF 'curl PATCH /repos/ownerone/app/pulls/5 {"state":"closed"}' "$STUB_LOG" || fail "not closed"
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4 and .feature == "F03"'
expect_event '.tool == "po-close" and .result == "ok" and .pr == 5 and .issue == 4'
end

begin "a core failure comment on the pull request records agent-error"
closable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment unchanged)")")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
end

begin "a core failure comment on the issue records agent-error"
closable_pr
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment finished)")")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
end

begin "a review finding that contains 'run ended with an error' is a failed build"
closable_pr
findings=$(jq -cn '{summary: "s", findings: [{severity: "critical", rule: "correctness", file: "a.ts", line: 1, what: "the import run ended with an error", why: "the reviewer could not be run on it"}]}')
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment review-findings "$findings")")")"
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory 'The build RUN ENDED WITH AN ERROR.')")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4'
end

begin "an agent-error comment written by po does not excuse the build"
closable_pr
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by po "$(core_comment review-failed)")")"
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by po "$(core_comment empty)")")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4'
end

begin "a failure comment older than the issue's latest approval does not excuse the build"
closable_pr
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment empty)" 2026-12-01T09:00:00Z)")"
answer "$PR_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment review-failed)" 2026-12-01T09:58:59Z)")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4'
end

begin "a failure comment from before a re-approval does not excuse the new build"
closable_pr
jq -cn '{at: "2026-12-01T11:00:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: 4, feature: "F03"}' >> "$JOURNAL/events.jsonl"
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment empty)" 2026-12-01T10:30:00Z)")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4'
end

begin "a failure comment after the latest approval, with a UTC offset, excuses the build"
closable_pr
answer "$ISSUE_COMMENTS" "$(jq -cs '.' <<< "$(comment_by factory "$(core_comment empty)" 2026-12-01T11:30:00+01:00)")"
tool "gave up" po-close 5
expect_status 0
expect_event '.tool == "outcome" and .result == "agent-error" and .issue == 4'
end

begin "unreadable events fail with an error event and close nothing"
closable_pr
echo 'not json' >> "$JOURNAL/events.jsonl"
tool "gave up" po-close 5
expect_status 1
expect_no_log "PATCH /repos/ownerone/app/pulls/5"
end

begin "an empty, multi-line or overlong reason is refused with no forge call"
tool "   " po-close 5
expect_status 2
tool "$(printf 'a\nb')" po-close 5
expect_status 2
tool "$(printf 'x%.0s' {1..201})" po-close 5
expect_status 2
no_forge_calls
end

begin "a closed or merged pull request is refused with an event and no outcome"
closable_pr
answer "$PR_PATH" "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4')"
tool "again" po-close 5
expect_status 3
answer "$PR_PATH" "$(pr_json closed '[]' "$HEAD_SHA" 'Closes #4' true "\"$MERGE_SHA\"")"
tool "again" po-close 5
expect_status 3
expect_no_log "PATCH /repos/ownerone/app/pulls/5"
expect_event '.tool == "po-close" and .result == "refused" and .pr == 5'
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "outcome recorded"; fi
end

begin "bad numbers, missing arguments and missing environment are refused with no forge call"
tool "reason" po-close x
expect_status 2
tool "reason" po-close
expect_status 2
tool_without PO_TOKEN po-close 5
expect_status 2
no_forge_calls
end

begin "a forge failure while closing fails with an error event and no outcome"
closable_pr
export STUB_API_FAIL_ON="PATCH /repos/ownerone/app/pulls/5"
tool "reason" po-close 5
expect_status 1
expect_event '.tool == "po-close" and .result == "error" and .pr == 5'
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "outcome recorded"; fi
end

echo "po-deployed"

DEPLOYED_DIR=""

deploy_case() {
  begin "$1"
  DEPLOYED_DIR="$CASE_DIR/status"
  mkdir -p "$DEPLOYED_DIR"
  loop_event_for_issue
  jq -cn --arg sha "$MERGE_SHA" '{at: "2026-12-01T10:01:00Z", tool: "po-merge", result: "ok", seconds: 1, pr: 5, issue: 4, feature: "F03", sha: $sha}' >> "$JOURNAL/events.jsonl"
}

deployed() {
  OUTPUT=$(env STATUS="$DEPLOYED_DIR" LOOP_POLL_SECONDS=0 LOOP_WAIT_LIMIT=0 LOOP_SLEEP="$TRUE_BIN" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-deployed" "$@" 2>&1)
  STATUS=$?
}

deploy_case "a deployed commit that is ok prints deployed and records merged"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:02:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output "deployed $MERGE_SHA"
expect_event '.tool == "outcome" and .result == "merged" and .issue == 4 and .feature == "F03"'
end

deploy_case "po-deployed runs itself once under timeout 570, so it returns before Bash's 600 seconds"
deployed "$MERGE_SHA"
expect_status 0
expect_output "pending"
OUTPUT=$(grep -A1 '^timeout ' "$STUB_LOG")
expect_output "timeout 570 $BASH -p $ROOT/bin/po-deployed --under-timeout
 $MERGE_SHA"
[ "$(grep -c '^timeout ' "$STUB_LOG")" = 1 ] || fail "not exactly one timeout"
end

deploy_case "a po-deployed cut by the timeout exits 124 and records nothing"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:02:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
before=$(cat "$JOURNAL/events.jsonl")
OUTPUT=$(env STATUS="$DEPLOYED_DIR" STUB_TIMEOUT_EXPIRE_ON="bin/po-deployed" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-deployed" "$MERGE_SHA" 2>&1)
STATUS=$?
expect_status 124
[ "$(cat "$JOURNAL/events.jsonl")" = "$before" ] || fail "an event was written"
end

deploy_case "a malformed events line does not hide the merge, and a failed outcome write is an error, not silence"
printf '{"tool": "po-merge", broken\n' >> "$JOURNAL/events.jsonl"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: false, at: "2026-12-01T10:02:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
jq -cn --arg sha "$LATER_SHA" '{at: "2026-12-01T10:03:00Z", tool: "po-merge", result: "ok", seconds: 1, pr: 6, issue: 8, feature: "F04", sha: $sha}' >> "$JOURNAL/events.jsonl"
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:04:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 1
expect_output_has "po-deployed: the outcome of issue 4 could not be recorded"
expect_event ".tool == \"po-deployed\" and .result == \"error\" and .sha == \"$MERGE_SHA\""
end

deploy_case "a malformed events line does not stop a pending wait"
printf 'not json\n' >> "$JOURNAL/events.jsonl"
deployed "$MERGE_SHA"
expect_status 0
expect_output "pending"
end

deploy_case "a second call for the same sha records no second outcome"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:02:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
deployed "$MERGE_SHA"
expect_output "deployed $MERGE_SHA"
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" = 1 ] || fail "a second outcome was recorded"
end

deploy_case "re-running the last sha with ok after the 5th failure leaves the streak at 5"
n=0
while [ "$n" -lt 4 ]; do
  n=$((n + 1))
  jq -cn --argjson n "$n" '{at: "2026-12-01T10:0\($n):00Z", tool: "po-approve", result: "ok", seconds: 1, issue: (20 + $n), feature: "F05"}' >> "$JOURNAL/events.jsonl"
  jq -cn --argjson n "$n" '{at: "2026-12-01T10:1\($n):00Z", tool: "outcome", result: "failed", seconds: 1, issue: (20 + $n), feature: "F05", why: "x"}' >> "$JOURNAL/events.jsonl"
done
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: false, at: "2026-12-01T10:20:00Z", error: "boom"}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
deployed "$MERGE_SHA"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:21:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
streak=$(JOURNAL="$JOURNAL" CORE="$CORE" FORGE_URL=https://forge.test PO_TOKEN=tok PATH="$HERE/stubs:$PATH" bash -c '. "$1"; . "$2"; loop_forge; count_fail_streak' x "$ROOT/bin/lib.sh" "$ROOT/bin/count.sh")
[ "$streak" = 5 ] || fail "streak was $streak, expected 5"
end

deploy_case "a deployed commit that is not ok prints build-error with the error and records failed"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: false, at: "2026-12-01T10:02:00Z", error: "npm test failed"}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output_has "build-error"
expect_output_has "npm test failed"
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4 and .feature == "F03"'
end

later_merge_event() {
  jq -cn --arg sha "$LATER_SHA" '{at: "2026-12-01T10:03:00Z", tool: "po-merge", result: "ok", seconds: 1, pr: 6, issue: 8, feature: "F04", sha: $sha}' >> "$JOURNAL/events.jsonl"
}

deploy_case "a later merge deployed ok prints superseded and records merged from that deploy"
later_merge_event
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:04:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output "superseded by $LATER_SHA"
expect_event '.tool == "outcome" and .result == "merged" and .issue == 4 and .feature == "F03" and (.why | contains("'"${LATER_SHA:0:12}"'"))'
expect_event '.tool == "po-deployed" and .result == "superseded" and .sha == "'"$MERGE_SHA"'"'
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" = 1 ] || fail "not exactly one outcome"
end

deploy_case "a later merge that failed to deploy prints superseded and records failed from that deploy"
later_merge_event
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, ok: false, at: "2026-12-01T10:04:00Z", error: "npm ci failed"}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output "superseded by $LATER_SHA"
expect_event '.tool == "outcome" and .result == "failed" and .issue == 4 and (.why | contains("npm ci failed"))'
end

deploy_case "a superseded build counts as no longer open"
later_merge_event
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:04:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
open=$(JOURNAL="$JOURNAL" bash -c '. "$1"; . "$2"; count_open' x "$ROOT/bin/lib.sh" "$ROOT/bin/count.sh")
[ "$open" = 0 ] || fail "count_open is $open"
end

deploy_case "a later merge whose deploy has no result yet is waited for, then recorded"
later_merge_event
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, at: "2026-12-01T10:04:00Z"}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_output "pending"
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "outcome recorded before the result was known"; fi
jq -cn --arg sha "$LATER_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:05:00Z", error: ""}' > "$CASE_DIR/ready.json"
cat > "$CASE_DIR/sleeper" <<SLEEP
#!/usr/bin/env bash
cp "$CASE_DIR/ready.json" "$DEPLOYED_DIR/deployed.json"
SLEEP
chmod +x "$CASE_DIR/sleeper"
OUTPUT=$(env STATUS="$DEPLOYED_DIR" LOOP_POLL_SECONDS=10 LOOP_WAIT_LIMIT=540 LOOP_SLEEP="$CASE_DIR/sleeper" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-deployed" "$MERGE_SHA" 2>&1)
STATUS=$?
expect_status 0
expect_output "superseded by $LATER_SHA"
expect_event '.tool == "outcome" and .result == "merged" and .issue == 4'
end

deploy_case "no change yet prints pending and records no outcome"
jq -cn --arg sha "$OTHER_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:00:00Z", error: ""}' > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output "pending"
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "outcome recorded"; fi
end

deploy_case "a missing status file is no change yet"
deployed "$MERGE_SHA"
expect_status 0
expect_output "pending"
end

deploy_case "a half-written status file is no change yet"
printf '{"sha": "%s", "ok' "$MERGE_SHA" > "$DEPLOYED_DIR/deployed.json"
deployed "$MERGE_SHA"
expect_status 0
expect_output "pending"
end

deploy_case "the poll waits and then sees the file written in the meantime"
jq -cn --arg sha "$MERGE_SHA" '{sha: $sha, ok: true, at: "2026-12-01T10:02:00Z", error: ""}' > "$CASE_DIR/ready.json"
cat > "$CASE_DIR/sleeper" <<SLEEP
#!/usr/bin/env bash
cp "$CASE_DIR/ready.json" "$DEPLOYED_DIR/deployed.json"
SLEEP
chmod +x "$CASE_DIR/sleeper"
OUTPUT=$(env STATUS="$DEPLOYED_DIR" LOOP_POLL_SECONDS=10 LOOP_WAIT_LIMIT=540 LOOP_SLEEP="$CASE_DIR/sleeper" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-deployed" "$MERGE_SHA" 2>&1)
STATUS=$?
expect_status 0
expect_output "deployed $MERGE_SHA"
end

deploy_case "a commit with no merge event is refused"
deployed "$OTHER_SHA"
expect_status 2
end

deploy_case "a bad commit id or missing argument is refused"
deployed abc
expect_status 2
deployed
expect_status 2
end

finish
