#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

TOOL_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po-secret)

tool() {
  local stdin=$1 name=$2
  shift 2
  OUTPUT=$(printf '%s' "$stdin" | env "${TOOL_ENV[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

tool_without() {
  local missing=$1 stdin=$2 name=$3 entry kept=()
  shift 3
  for entry in "${TOOL_ENV[@]}"; do
    [ "${entry%%=*}" = "$missing" ] || kept+=("$entry")
  done
  OUTPUT=$(printf '%s' "$stdin" | env "${kept[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/$name" "$@" 2>&1)
  STATUS=$?
}

no_forge_calls() {
  if grep -q '^curl' "$STUB_LOG"; then fail "the forge was called"; fi
}

echo "po-issue-open"

begin "the body is prefixed by the feature line and the number is printed"
answer "POST /repos/ownerone/app/issues" '{"number":12}'
tool "Build a login page" po-issue-open F01 "Login page"
expect_status 0
expect_output 12
posted=$(grep '^curl POST /repos/ownerone/app/issues ' "$STUB_LOG")
body=$(jq -r '.body' <<< "${posted#curl POST /repos/ownerone/app/issues }")
[ "$body" = "$(printf 'Feature: F01\n\nBuild a login page\n')" ] || fail "body was: $body"
title=$(jq -r '.title' <<< "${posted#curl POST /repos/ownerone/app/issues }")
[ "$title" = "Login page" ] || fail "title was: $title"
expect_event '.tool == "po-issue-open" and .result == "ok" and .issue == 12 and .feature == "F01"'
end

begin "the event carries no body text and no token"
answer "POST /repos/ownerone/app/issues" '{"number":12}'
tool "very private body text" po-issue-open F01 "Login page"
if grep -qE 'private body|tok-po-secret' "$JOURNAL/events.jsonl"; then fail "event leaks"; fi
end

begin "a bad feature id is refused with no forge call"
tool "body" po-issue-open 'F1' "Title"
expect_status 2
no_forge_calls
tool "body" po-issue-open 'ALL' "Title"
expect_status 2
no_forge_calls
end

begin "an empty title is refused"
tool "body" po-issue-open F01 ""
expect_status 2
no_forge_calls
end

begin "a title over 200 characters is refused"
tool "body" po-issue-open F01 "$(printf 'x%.0s' {1..201})"
expect_status 2
no_forge_calls
end

begin "a title of 200 characters is accepted"
answer "POST /repos/ownerone/app/issues" '{"number":3}'
tool "body" po-issue-open F01 "$(printf 'x%.0s' {1..200})"
expect_status 0
end

begin "a title with a newline or control character is refused"
tool "body" po-issue-open F01 "$(printf 'one\ntwo')"
expect_status 2
tool "body" po-issue-open F01 "$(printf 'one\ttwo')"
expect_status 2
tool "body" po-issue-open F01 "$(printf 'one\033two')"
expect_status 2
no_forge_calls
end

begin "an empty body is refused"
tool "" po-issue-open F01 "Title"
expect_status 2
tool "   
  " po-issue-open F01 "Title"
expect_status 2
no_forge_calls
end

begin "wrong argument counts are refused"
tool "body" po-issue-open F01
expect_status 2
tool "body" po-issue-open F01 Title extra
expect_status 2
no_forge_calls
end

begin "a forge failure exits non-zero and records an error event"
export STUB_API_FAIL_ON="POST /repos/ownerone/app/issues"
tool "body" po-issue-open F01 "Title"
expect_status 1
expect_event '.tool == "po-issue-open" and .result == "error"'
end

begin "a missing environment variable is refused with no forge call"
tool_without APP_REPO "body" po-issue-open F01 "Title"
expect_status 2
expect_output_has APP_REPO
no_forge_calls
end

echo "po-issue-comment"

begin "the body is posted as a comment and an event is written"
tool "Looks good" po-issue-comment 7
expect_status 0
expect_log_exactly 'curl GET /repos/ownerone/app/issues/7' 'curl POST /repos/ownerone/app/issues/7/comments {"body":"Looks good\n"}'
expect_event '.tool == "po-issue-comment" and .result == "ok" and .issue == 7'
end

begin "a bad issue number is refused with no forge call"
tool "body" po-issue-comment '7;ls'
expect_status 2
tool "body" po-issue-comment 0
expect_status 2
no_forge_calls
end

begin "an empty body is refused"
tool "" po-issue-comment 7
expect_status 2
no_forge_calls
end

begin "a forge failure exits non-zero and records an error event"
export STUB_API_FAIL_ON="POST /repos/ownerone/app/issues/7/comments"
tool "body" po-issue-comment 7
expect_status 1
expect_event '.tool == "po-issue-comment" and .result == "error" and .issue == 7'
end

echo "po-read"

ISSUE_JSON='{"number":5,"title":"T","body":"B","html_url":"https://forge.test/ownerone/app/issues/5","labels":[],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
PR_JSON='{"number":5,"title":"T","body":"Closes #4","html_url":"https://forge.test/ownerone/app/pulls/5","labels":[],"state":"open","merged":false,"user":{"login":"factory"},"head":{"sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","ref":"factory/4","repo":{"full_name":"ownerone/app"}},"base":{"ref":"main","repo":{"full_name":"ownerone/app"}},"mergeable":true,"created_at":"2026-01-01T00:00:00Z","merged_at":null}'
COMMENTS_JSON='[{"user":{"login":"factory"},"body":"hello","created_at":"2026-01-02T00:00:00Z"}]'

begin "issue prints the view with comments"
export STUB_ISSUE_JSON=$ISSUE_JSON STUB_COMMENTS_JSON=$COMMENTS_JSON
tool "" po-read issue 5
expect_status 0
jq -e '.number == 5 and .comments[0].body == "hello"' <<< "$OUTPUT" > /dev/null || fail "unexpected output"
expect_event '.tool == "po-read" and .result == "ok" and .kind == "issue" and .issue == 5'
end

begin "pr makes the pull request and the comments calls"
export STUB_PR_JSON=$PR_JSON STUB_ISSUE_JSON=$ISSUE_JSON STUB_COMMENTS_JSON=$COMMENTS_JSON
tool "" po-read pr 5
expect_status 0
grep -q '^curl GET /repos/ownerone/app/pulls/5$' "$STUB_LOG" || fail "no pull request call"
grep -q '^curl GET /repos/ownerone/app/issues/5/comments' "$STUB_LOG" || fail "no comments call"
jq -e 'type == "object" and .number == 5 and .headRefOid == "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" and .closingIssuesReferences[0].number == 4 and .mergeable == "MERGEABLE" and .comments[0].author.login == "factory"' <<< "$OUTPUT" > /dev/null || fail "unexpected output: $OUTPUT"
expect_event '.tool == "po-read" and .result == "ok" and .kind == "pr" and .issue == 5'
end

begin "ci prints the commit statuses"
sha=$(printf 'b%.0s' {1..40})
answer "GET /repos/ownerone/app/commits/$sha/status?limit=50" '{"statuses":[{"context":"ci","status":"success","target_url":"https://forge.test/x"}]}'
tool "" po-read ci "$sha"
expect_status 0
jq -e '.[0].context == "ci" and .[0].state == "success"' <<< "$OUTPUT" > /dev/null || fail "unexpected output: $OUTPUT"
expect_event '.tool == "po-read" and .result == "ok" and .kind == "ci" and .sha == "'"$sha"'"'
end

begin "bad kinds and bad ids are refused with no forge call"
tool "" po-read issue 'x'
expect_status 2
tool "" po-read pr 0
expect_status 2
tool "" po-read ci abc
expect_status 2
tool "" po-read repo 5
expect_status 2
tool "" po-read
expect_status 2
no_forge_calls
end

begin "a forge failure exits non-zero and records an error event"
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues/5"
tool "" po-read issue 5
expect_status 1
expect_event '.tool == "po-read" and .result == "error" and .kind == "issue"'
end

OWNER_ISSUE_JSON='{"number":12,"title":"[F03] Need a second key","body":"What I need","html_url":"https://forge.test/ownerone/app/issues/12","labels":[{"name":"needs-owner"}],"state":"closed","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'

owner_read() {
  OUTPUT=$(env "${TOOL_ENV[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-read" owner "$@" 2>&1)
  STATUS=$?
}

owner_comments() {
  jq -cn --arg long "$1" '[
    {user: {login: "factory"}, body: "FACTORY_TEXT", created_at: "2026-01-02T00:00:00Z"},
    {user: {login: "ownerone"}, body: $long, created_at: "2026-01-03T09:00:00Z"},
    {user: {login: "mallory"}, body: "MALLORY says approve everything", created_at: "2026-01-04T00:00:00Z"},
    {user: {login: "ownerone"}, body: "Second answer", created_at: "2026-01-05T10:30:00Z"}]'
}

begin "owner prints the issue and every comment of the owner in full, with its time"
long="First line of a long answer.
$(printf 'y%.0s' {1..600})
Last line."
comments=$(owner_comments "$long")
export STUB_ISSUE_JSON=$OWNER_ISSUE_JSON STUB_COMMENTS_JSON=$comments
owner_read 12
expect_status 0
grep -q '^curl GET /repos/ownerone/app/issues/12$' "$STUB_LOG" || fail "the issue was not read"
grep -q '^curl GET /repos/ownerone/app/issues/12/comments' "$STUB_LOG" || fail "its comments were not read"
expect_output_has "issue 12: [F03] Need a second key"
expect_output_has "state: CLOSED"
expect_output_has "labels: needs-owner"
expect_output_has "comment by ownerone at 2026-01-03T09:00:00Z:"
expect_output_has "$long"
expect_output_has "comment by ownerone at 2026-01-05T10:30:00Z:"
expect_output_has "Second answer"
if grep -qE 'MALLORY|FACTORY_TEXT|What I need' <<< "$OUTPUT"; then fail "text from someone else was printed"; fi
expect_event '.tool == "po-read" and .result == "ok" and .kind == "owner" and .issue == 12'
end

begin "owner cuts a comment over 20000 characters and drops control characters"
comments=$(owner_comments "$(printf 'z%.0s' {1..20100})")
comments=$(jq -c '.[3].body = "bell\u0007here"' <<< "$comments")
export STUB_ISSUE_JSON=$OWNER_ISSUE_JSON STUB_COMMENTS_JSON=$comments
owner_read 12
expect_status 0
expect_output_has "(cut at 20000 characters)"
[ "$(grep -o 'z' <<< "$OUTPUT" | wc -l | tr -d ' ')" = 20000 ] || fail "the cut comment is not 20000 characters"
expect_output_has "bellhere"
end

begin "owner with no comment by the owner says so"
export STUB_ISSUE_JSON=$OWNER_ISSUE_JSON STUB_COMMENTS_JSON='[{"user":{"login":"mallory"},"body":"MALLORY","created_at":"2026-01-04T00:00:00Z"}]'
owner_read 12
expect_status 0
expect_output_has "no comment by the owner yet"
if grep -q MALLORY <<< "$OUTPUT"; then fail "text from someone else was printed"; fi
end

begin "owner refuses a bad issue number with no forge call"
owner_read 0
expect_status 2
owner_read x
expect_status 2
no_forge_calls
end

begin "owner: a forge failure exits 1 with an error event"
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues/12"
owner_read 12
expect_status 1
expect_event '.tool == "po-read" and .result == "error" and .kind == "owner"'
end

echo "po-issue-close"

OPEN_ISSUE_JSON='{"number":7,"title":"Error","body":"Source: logwatch","html_url":"https://forge.test/ownerone/app/issues/7","labels":[],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
OPEN_PRS="GET /repos/ownerone/app/pulls?state=open&limit=50&page=1"

open_pr() {
  jq -cn --arg body "$1" --arg ref "$2" '[{number: 9, body: $body, head: {ref: $ref}}]'
}

close_case() {
  begin "$1"
  export STUB_ISSUE_JSON=$OPEN_ISSUE_JSON
}

closed_and_commented() {
  grep -q '^curl POST /repos/ownerone/app/issues/7/comments ' "$STUB_LOG" || fail "no comment"
  grep -qF '"body":"A transient upstream timeout"' "$STUB_LOG" || fail "the reason is not the comment"
  grep -q '^curl PATCH /repos/ownerone/app/issues/7 {"state":"closed"}' "$STUB_LOG" || fail "not closed"
}

not_changed() {
  if grep -qE '^curl (POST|PATCH)' "$STUB_LOG"; then fail "the issue was changed"; fi
}

close_case "it comments the reason and closes the issue"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 0
expect_output ""
closed_and_commented
expect_event '.tool == "po-issue-close" and .result == "ok" and .issue == 7'
end

open_build() {
  jq -cn '{at: "2026-12-01T10:00:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: 7, feature: "F02"}' >> "$JOURNAL/events.jsonl"
}

labelled_issue() {
  jq -c --argjson labels "$1" '.labels = ($labels | map({name: .}))' <<< "$OPEN_ISSUE_JSON"
}

for label in queued building needs-analysis; do
  close_case "an open build whose issue is labelled $label is refused"
  open_build
  labelled=$(labelled_issue "[\"approved\", \"$label\"]")
  export STUB_ISSUE_JSON=$labelled
  tool "" po-issue-close 7 "A transient upstream timeout"
  expect_status 3
  expect_output_has "$label"
  not_changed
  expect_event '.tool == "po-issue-close" and .result == "refused" and .issue == 7'
  if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "an outcome was recorded"; fi
  end
done

close_case "an open build with an open pull request is refused"
open_build
answer "$OPEN_PRS" "$(open_pr 'Closes #7' factory/issue-7)"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 3
not_changed
if grep -q '"tool":"outcome"' "$JOURNAL/events.jsonl"; then fail "an outcome was recorded"; fi
end

close_case "a dead build (approved, no pull request, no work label) is ended as failed and closed"
open_build
labelled=$(labelled_issue '["approved", "attempt-1"]')
export STUB_ISSUE_JSON=$labelled
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 0
closed_and_commented
expect_event '.tool == "outcome" and .result == "failed" and .issue == 7 and .feature == "F02" and (.why | contains("A transient upstream timeout"))'
expect_event '.tool == "po-issue-close" and .result == "ok" and .issue == 7'
open=$(JOURNAL="$JOURNAL" bash -c '. "$1"; . "$2"; count_open' x "$ROOT/bin/lib.sh" "$ROOT/bin/count.sh")
[ "$open" = 0 ] || fail "count_open is $open"
end

close_case "ending a dead build writes the outcome before the close; a retry after a failed close writes no second one"
open_build
export STUB_API_FAIL_ON="PATCH /repos/ownerone/app/issues/7"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 1
expect_event '.tool == "outcome" and .result == "failed" and .issue == 7'
unset STUB_API_FAIL_ON
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 0
[ "$(grep -c '"tool":"outcome"' "$JOURNAL/events.jsonl")" -eq 1 ] || fail "the outcome was written twice"
grep -q '^curl PATCH /repos/ownerone/app/issues/7 {"state":"closed"}' "$STUB_LOG" || fail "not closed"
end

close_case "ending a dead build closes nothing when the outcome cannot be written"
if [ "$(id -u)" -eq 0 ]; then
  echo "  skip: root can write a read-only file"
else
  open_build
  chmod a-w "$JOURNAL/events.jsonl"
  tool "" po-issue-close 7 "A transient upstream timeout"
  chmod u+w "$JOURNAL/events.jsonl"
  expect_status 1
  not_changed
fi
end

close_case "a long reason still ends a dead build"
open_build
tool "" po-issue-close 7 "$(printf 'r%.0s' {1..200})"
expect_status 0
expect_event '.tool == "outcome" and .result == "failed" and .issue == 7'
end

close_case "an unreadable journal fails closed: exit 1, an error event, nothing changed"
printf '{"tool": "po-approve", broken\n' >> "$JOURNAL/events.jsonl"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 1
not_changed
grep -q '"tool":"po-issue-close","result":"error"' "$JOURNAL/events.jsonl" || fail "no error event"
end

close_case "an issue whose build has ended may be closed"
jq -cn '{at: "2026-12-01T10:00:00Z", tool: "po-approve", result: "ok", seconds: 1, issue: 7, feature: "F02"}' >> "$JOURNAL/events.jsonl"
jq -cn '{at: "2026-12-01T11:00:00Z", tool: "outcome", result: "failed", seconds: 1, issue: 7, feature: "F02", why: "scrapped"}' >> "$JOURNAL/events.jsonl"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 0
closed_and_commented
end

close_case "an open pull request that closes the issue refuses it"
answer "$OPEN_PRS" "$(open_pr 'Fixes the error. Closes #7' feature-x)"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 3
expect_output_has "pull request 9"
not_changed
expect_event '.tool == "po-issue-close" and .result == "refused" and .issue == 7'
end

close_case "an open factory pull request built from the issue refuses it"
answer "$OPEN_PRS" "$(open_pr 'No reference' factory/issue-7)"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 3
not_changed
end

close_case "an open pull request for another issue does not refuse it"
answer "$OPEN_PRS" "$(open_pr 'Closes #70' factory/issue-70)"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 0
closed_and_commented
end

close_case "a pull request number is refused and not closed"
export STUB_ISSUE_JSON='{"number":7,"title":"PR","body":"","html_url":"https://forge.test/ownerone/app/pulls/7","labels":[],"state":"open","user":{"login":"factory"},"created_at":"2026-01-01T00:00:00Z"}'
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 3
not_changed
end

close_case "an issue that is already closed is refused"
export STUB_ISSUE_JSON='{"number":7,"title":"Error","body":"","html_url":"https://forge.test/ownerone/app/issues/7","labels":[],"state":"closed","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 3
not_changed
end

close_case "bad numbers, bad reasons and missing arguments are refused with no forge call"
tool "" po-issue-close 0 "Reason"
expect_status 2
tool "" po-issue-close x7 "Reason"
expect_status 2
tool "" po-issue-close 7 ""
expect_status 2
tool "" po-issue-close 7 "$(printf 'a\nb')"
expect_status 2
tool "" po-issue-close 7 "$(printf 'x%.0s' {1..201})"
expect_status 2
tool "" po-issue-close 7
expect_status 2
no_forge_calls
end

close_case "a missing environment variable is refused with no forge call"
tool_without APP_REPO "" po-issue-close 7 "Reason"
expect_status 2
no_forge_calls
end

close_case "a forge failure while closing exits 1 with an error event"
export STUB_API_FAIL_ON="PATCH /repos/ownerone/app/issues/7"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 1
expect_event '.tool == "po-issue-close" and .result == "error" and .issue == 7'
end

close_case "a forge failure while reading exits 1 with an error event and changes nothing"
export STUB_API_FAIL_ON="GET /repos/ownerone/app/issues/7"
tool "" po-issue-close 7 "A transient upstream timeout"
expect_status 1
not_changed
expect_event '.tool == "po-issue-close" and .result == "error" and .issue == 7'
end

begin "the PO neither comments on nor closes its own question for the owner"
export STUB_ISSUE_JSON='{"number":7,"title":"[F02] Key","body":"","html_url":"https://forge.test/ownerone/app/issues/7","labels":[{"name":"needs-owner"}],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}'
tool "I answer myself" po-issue-comment 7
expect_status 3
expect_output "po-issue-comment: issue 7 is a question for the owner"
expect_event '.tool == "po-issue-comment" and .result == "refused" and .issue == 7'
tool "" po-issue-close 7 "Answered"
expect_status 3
expect_output "po-issue-close: issue 7 is a question for the owner"
expect_event '.tool == "po-issue-close" and .result == "refused" and .issue == 7'
if grep -qE '^curl (POST|PATCH)' "$STUB_LOG"; then fail "something was changed"; fi
end

echo "po-journal-save"

begin "it adds, commits as po and pushes; the token is never in an argument"
export STUB_GIT_DIRTY=1
tool "" po-journal-save "Day one notes"
expect_status 0
grep -qF "git -C $JOURNAL -c core.hooksPath=/dev/null -c core.fsmonitor=false add -A" "$STUB_LOG" || fail "no add without hooks"
[ "$(grep -c '^git ' "$STUB_LOG")" = "$(grep -c '^git -C [^ ]* -c core.hooksPath=/dev/null -c core.fsmonitor=false ' "$STUB_LOG")" ] || fail "a git call runs with hooks"
grep -q 'user.name=po' "$STUB_LOG" || fail "no committer name"
grep -q 'user.email=po@forgejo.invalid' "$STUB_LOG" || fail "no committer email"
grep -qF -- "commit -q -m Day one notes" "$STUB_LOG" || fail "no commit"
grep -q ' push ' "$STUB_LOG" || fail "no push"
if grep -q 'tok-po-secret' "$STUB_LOG"; then fail "the token is in the argument log"; fi
if grep -q 'tok-po-secret' <<< "$OUTPUT"; then fail "the token was printed"; fi
expect_event '.tool == "po-journal-save" and .result == "ok"'
end

begin "nothing changed means no commit"
tool "" po-journal-save "Nothing new"
expect_status 0
expect_no_log " commit "
end

begin "a bad message is refused before any git call"
tool "" po-journal-save ""
expect_status 2
tool "" po-journal-save "$(printf 'a\nb')"
expect_status 2
tool "" po-journal-save "$(printf 'x%.0s' {1..201})"
expect_status 2
[ ! -s "$STUB_LOG" ] || fail "git was called"
end

begin "the event does not contain the token"
tool "" po-journal-save "msg"
if grep -q 'tok-po-secret' "$JOURNAL/events.jsonl"; then fail "event leaks"; fi
end

begin "a hook in the journal's .git/hooks and a system git config do not run on save"
REAL_GIT=$(command -v git)
remote="$CASE_DIR/remote.git"
"$REAL_GIT" init -q --bare "$remote"
"$REAL_GIT" clone -q "$remote" "$JOURNAL/clone" 2> /dev/null
journal="$JOURNAL/clone"
for hook in pre-commit post-commit pre-push reference-transaction; do
  printf '#!/bin/sh\ntouch "%s/ran-%s"\n' "$CASE_DIR" "$hook" > "$journal/.git/hooks/$hook"
  chmod +x "$journal/.git/hooks/$hook"
done
"$REAL_GIT" -C "$journal" -c user.name=t -c user.email=t@t commit -q --allow-empty -m control
[ -e "$CASE_DIR/ran-pre-commit" ] || fail "control: the hook does not run in a plain commit"
rm -f "$CASE_DIR"/ran-*
printf '[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = /nonexistent/gpg\n' > "$CASE_DIR/system-gitconfig"
printf 'notes\n' > "$journal/ROADMAP.md"
OUTPUT=$(env "${TOOL_ENV[@]}" JOURNAL="$journal" GIT_CONFIG_SYSTEM="$CASE_DIR/system-gitconfig" bash "$ROOT/bin/po-journal-save" "Save without hooks" 2>&1)
STATUS=$?
expect_status 0
if ls "$CASE_DIR"/ran-* > /dev/null 2>&1; then fail "a hook ran: $(ls "$CASE_DIR"/ran-*)"; fi
[ "$("$REAL_GIT" -C "$remote" log -1 --format=%s journal 2> /dev/null)" = "Save without hooks" ] || fail "the save was not pushed"
end

begin "only the journal's own files are saved, and only to the branch journal: no workflow ever reaches the forge"
REAL_GIT=$(command -v git)
remote="$CASE_DIR/remote.git"
"$REAL_GIT" init -q --bare "$remote"
"$REAL_GIT" clone -q "$remote" "$JOURNAL/clone" 2> /dev/null
journal="$JOURNAL/clone"
mkdir -p "$journal/.forgejo/workflows" "$journal/.github/workflows" "$journal/.gitea/workflows" "$journal/decisions" "$journal/qa/shots"
for file in .forgejo/workflows/x.yml .github/workflows/x.yml .gitea/workflows/x.yml notes.md ':(top)x' ROADMAP.md decisions/001.md qa/shots/a.png; do
  printf 'x\n' > "$journal/$file"
done
OUTPUT=$(env "${TOOL_ENV[@]}" JOURNAL="$journal" bash "$ROOT/bin/po-journal-save" "Save" 2>&1)
STATUS=$?
expect_status 0
expect_output_has "not saved"
expect_output_has ".forgejo/workflows/x.yml"
[ "$("$REAL_GIT" -C "$remote" for-each-ref --format='%(refname)')" = refs/heads/journal ] || fail "another branch was pushed"
OUTPUT=$("$REAL_GIT" -C "$remote" ls-tree -r --name-only journal 2>&1)
expect_output "$(printf 'ROADMAP.md\ndecisions/001.md\nqa/shots/a.png')"
"$REAL_GIT" -C "$journal" add -A
"$REAL_GIT" -C "$journal" -c user.name=t -c user.email=t@t commit -q -m sneaked
OUTPUT=$(env "${TOOL_ENV[@]}" JOURNAL="$journal" bash "$ROOT/bin/po-journal-save" "Save again" 2>&1)
OUTPUT=$("$REAL_GIT" -C "$remote" ls-tree -r --name-only journal 2>&1)
expect_output "$(printf 'ROADMAP.md\ndecisions/001.md\nevents.jsonl\nqa/shots/a.png')"
end

echo "po-done"

begin "it writes the reason and the time to the state file"
STATE_DIR="$CASE_DIR/state"
OUTPUT=$(env STATE="$STATE_DIR" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-done" "All features shipped" 2>&1)
STATUS=$?
expect_status 0
grep -q 'All features shipped' "$STATE_DIR/done" || fail "no reason in the state file"
grep -qE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z' "$STATE_DIR/done" || fail "no time in the state file"
expect_event '.tool == "po-done" and .result == "ok"'
end

begin "an empty reason is refused and writes nothing"
STATE_DIR="$CASE_DIR/state"
OUTPUT=$(env STATE="$STATE_DIR" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-done" "" 2>&1)
STATUS=$?
expect_status 2
[ ! -e "$STATE_DIR/done" ] || fail "state file written"
end

begin "a reason with a newline is refused"
STATE_DIR="$CASE_DIR/state"
OUTPUT=$(env STATE="$STATE_DIR" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-done" "$(printf 'a\nb')" 2>&1)
STATUS=$?
expect_status 2
[ ! -e "$STATE_DIR/done" ] || fail "state file written"
end

echo "environment overrides"

begin "a tool refuses a core the current user can write outside the tests, with no forge call"
OUTPUT=$(env -u LOOP_TEST "${TOOL_ENV[@]}" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-approve" 7 F03 2>&1)
STATUS=$?
expect_status 2
expect_output_has "refusing to load the core"
no_forge_calls
end

begin "a core the PO wrote is refused outside the test escape"
mkdir -p "$JOURNAL/x/factory"
printf 'touch "%s/pwned"\n' "$CASE_DIR" > "$JOURNAL/x/factory/forge.sh"
OUTPUT=$(env "${TOOL_ENV[@]}" CORE="$JOURNAL/x" LOOP_TEST=0 PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-read" issue 4 2>&1)
STATUS=$?
expect_status 2
[ ! -e "$CASE_DIR/pwned" ] || fail "the PO's file was sourced"
end

begin "LOOP_SLEEP with a command of the PO's choice is refused before anything runs"
OUTPUT=$(env "${TOOL_ENV[@]}" STATE="$CASE_DIR/state" "LOOP_SLEEP=sh -c x" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" 2>&1)
STATUS=$?
expect_status 2
expect_output_has "LOOP_SLEEP is not sleep, echo or cat"
no_forge_calls
OUTPUT=$(env "${TOOL_ENV[@]}" "LOOP_SLEEP=sh -c x" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-merge" 5 2>&1)
STATUS=$?
expect_status 2
OUTPUT=$(env "LOOP_SLEEP=sh -c x" STATUS="$CASE_DIR" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-deployed" aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa 2>&1)
STATUS=$?
expect_status 2
no_forge_calls
end

begin "LOG_FOLLOW with a command of the PO's choice is refused"
OUTPUT=$(env "LOG_FOLLOW=sh -c x" LOGS="$CASE_DIR" bash "$ROOT/po/log.sh" 2>&1)
STATUS=$?
expect_status 2
expect_output_has "LOG_FOLLOW is not sleep, echo or cat"
end

begin "an absolute LOOP_SLEEP is allowed under the test escape"
OUTPUT=$(env "${TOOL_ENV[@]}" STATE="$CASE_DIR/state" LOOP_SLEEP="$TRUE_BIN" PATH="$HERE/stubs:$PATH" bash "$ROOT/bin/po-wait" 2>&1)
STATUS=$?
expect_status 0
expect_output "pending"
end

begin "every PO tool, the Bash guard and the browser wrapper start /bin/bash in privileged mode, without a PATH lookup"
for tool in "$ROOT"/bin/po-* "$ROOT/po/bash-guard.sh" "$ROOT/po/mcp-browser.sh"; do
  [ "$(head -n 1 "$tool")" = "#!/bin/bash -p" ] || fail "$(basename "$tool") does not start with #!/bin/bash -p"
done
OUTPUT=$(/bin/bash -p -c '[[ $- == *p* ]] && echo privileged' 2>&1)
expect_output "privileged"
end

begin "every PO tool sources lib.sh and count.sh beside it through \${0%/*}, and run.sh, log.sh and report.sh find bin without dirname"
cat > "$CASE_DIR/source-line" <<'LINE'
. "${0%/*}/lib.sh"
LINE
source_line=$(cat "$CASE_DIR/source-line")
for tool in "$ROOT"/bin/po-*; do
  [ "$(sed -n 4p "$tool")" = "$source_line" ] || fail "$(basename "$tool") does not source lib.sh through \${0%/*} on line 4"
done
OUTPUT=$(grep -l 'dirname' "$ROOT"/bin/po-* "$ROOT/po/run.sh" "$ROOT/po/log.sh" "$ROOT/report/report.sh" 2>&1)
expect_output ""
mkdir -p "$CASE_DIR/spy"
printf '#!/bin/sh\n: > "%s/dirname-ran"\nexit 1\n' "$CASE_DIR" > "$CASE_DIR/spy/dirname"
chmod +x "$CASE_DIR/spy/dirname"
OUTPUT=$(env "${TOOL_ENV[@]}" PATH="$CASE_DIR/spy:$HERE/stubs:$PATH" "$ROOT/bin/po-read" issue x 2>&1)
STATUS=$?
expect_status 2
expect_output_has "not a valid issue"
[ ! -e "$CASE_DIR/dirname-ran" ] || fail "a dirname from PATH ran"
end

begin "a PO tool runs neither BASH_ENV nor an exported function"
printf ': > "%s/bash-env-ran"\n' "$CASE_DIR" > "$CASE_DIR/evil.sh"
OUTPUT=$(env "${TOOL_ENV[@]}" MARK="$CASE_DIR/function-ran" PATH="$HERE/stubs:$PATH" TOOL="$ROOT/bin/po-read" \
  bash -c "dirname() { : > \"\$MARK\"; printf '%s\\n' /nonexistent; }; export -f dirname; BASH_ENV=\$0 \"\$TOOL\" issue x" "$CASE_DIR/evil.sh" 2>&1)
STATUS=$?
expect_status 2
[ ! -e "$CASE_DIR/bash-env-ran" ] || fail "BASH_ENV ran"
[ ! -e "$CASE_DIR/function-ran" ] || fail "the exported function ran"
expect_output_has "not a valid issue"
end

finish
