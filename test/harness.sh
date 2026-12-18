#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
CORE=${CORE:-$ROOT/.core}
TRUE_BIN=$(type -P true)
export LOOP_TEST=1
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

PASSED=0
FAILED=0
CASE=""
CASE_OK=1
STATUS=0
OUTPUT=""

begin() {
  CASE=$1
  CASE_OK=1
  CASE_DIR="$WORK/$RANDOM$RANDOM"
  mkdir -p "$CASE_DIR/api" "$CASE_DIR/journal"
  : > "$CASE_DIR/stub.log"
  unset STUB_GIT_DIRTY STUB_API_FAIL_ON STUB_PR_JSON STUB_ISSUE_JSON STUB_COMMENTS_JSON
  export STUB_LOG="$CASE_DIR/stub.log" STUB_API_DIR="$CASE_DIR/api"
  export JOURNAL="$CASE_DIR/journal" CORE
  export LOOP_POLL_SECONDS=0 LOOP_WAIT_LIMIT=0 LOOP_SLEEP="$TRUE_BIN"
}

run() {
  OUTPUT=$(PATH="$HERE/stubs:$PATH" bash -c 'set -euo pipefail; . "$1"; shift; "$@"' run "$ROOT/bin/lib.sh" "$@" 2>&1)
  STATUS=$?
}

run_script() {
  OUTPUT=$(PATH="$HERE/stubs:$PATH" bash -c 'set -euo pipefail; . "$1"; eval "$2"' run "$ROOT/bin/lib.sh" "$1" 2>&1)
  STATUS=$?
}

fail() {
  CASE_OK=0
  echo "  FAIL [$CASE] $1"
}

end() {
  if [ "$CASE_OK" -eq 1 ]; then
    PASSED=$((PASSED + 1))
    echo "  ok   $CASE"
  else
    FAILED=$((FAILED + 1))
    printf '%s\n' "$OUTPUT" | while IFS= read -r line; do echo "       | $line"; done
    sed 's/^/       log: /' "$STUB_LOG"
  fi
}

expect_status() {
  if [ "$STATUS" -ne "$1" ]; then fail "exit status $STATUS, expected $1"; fi
}

expect_output() {
  if [ "$OUTPUT" != "$1" ]; then fail "output '$OUTPUT', expected '$1'"; fi
}

expect_output_has() {
  if ! grep -qF -- "$1" <<< "$OUTPUT"; then fail "output '$OUTPUT' lacks '$1'"; fi
}

expect_log_exactly() {
  local expected actual
  expected=$(printf '%s\n' "$@")
  actual=$(cat "$STUB_LOG")
  if [ "$actual" != "$expected" ]; then
    fail "calls differ"
    printf '    expected:\n%s\n    actual:\n%s\n' "$expected" "$actual"
  fi
}

expect_no_log() {
  if grep -qF -- "$1" "$STUB_LOG"; then fail "unexpected call: $1"; fi
}

expect_event() {
  local events="$JOURNAL/events.jsonl"
  if [ ! -f "$events" ] || ! jq -cR 'fromjson? | select(type == "object")' "$events" | jq -es --argjson ignored null "any(.[]; $1)" > /dev/null 2>&1; then
    fail "no event matches: $1"
  fi
}

answer() {
  printf '%s\n' "$2" > "$STUB_API_DIR/$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-200)"
}

answer_seq() {
  local key n=0 response
  key="$STUB_API_DIR/$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-200)"
  shift
  for response in "$@"; do
    n=$((n + 1))
    printf '%s\n' "$response" > "$key.$n"
  done
}

core_comment() {
  local kind=$1 dir posted="" core_env numbers
  dir=$(mktemp -d "$WORK/core.XXXXXX")
  mkdir -p "$dir/api"
  core_env=(env STUB_LOG="$dir/log" STUB_API_DIR="$dir/api" GITHUB_SERVER_URL=https://forge.test FACTORY_TOKEN=tok-core PATH="$HERE/stubs:$PATH")
  numbers=(--model m --agent failure --turns 1 --cost 0 --seconds 1 --denials 0)
  case $kind in
    spec-failed)
      "${core_env[@]}" STUB_ISSUE_JSON='{"number":4,"title":"t","body":"b","html_url":"https://forge.test/ownerone/app/issues/4","labels":[],"state":"open","user":{"login":"ownerone"},"created_at":"2026-01-01T00:00:00Z"}' \
        bash "$CORE/factory/spec/write.sh" --repo ownerone/app --issue 4 --run 1 --model m --out "$dir/out" --stop failed > /dev/null 2>&1
      cat "$dir/out/comment.md"
      ;;
    review-failed)
      bash "$CORE/factory/review/comment.sh" --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --model m --not-run failed
      ;;
    gate-review-failed)
      bash "$CORE/factory/gate.sh" review --round 1 --ci success --review failed | sed -n 2p
      ;;
    review-findings)
      printf '%s\n' "$2" > "$dir/findings.json"
      bash "$CORE/factory/review/comment.sh" --head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --model m --findings "$dir/findings.json" \
        --turns 1 --cost 0 --seconds 1 --denials 0
      ;;
    empty)
      "${core_env[@]}" bash "$CORE/factory/implement/report.sh" empty --repo ownerone/app --issue 4 --pr 5 --branch factory/issue-4 --agent failure > /dev/null 2>&1
      posted=4
      ;;
    unchanged)
      "${core_env[@]}" bash "$CORE/factory/implement/report.sh" unchanged --repo ownerone/app --issue 4 --pr 5 --agent failure --role fix > /dev/null 2>&1
      posted=5
      ;;
    fixed)
      "${core_env[@]}" bash "$CORE/factory/implement/report.sh" fixed --repo ownerone/app --issue 4 --pr 5 --role fix "${numbers[@]}" > /dev/null 2>&1
      posted=5
      ;;
    finished)
      "${core_env[@]}" bash "$CORE/factory/implement/report.sh" finished --repo ownerone/app --issue 4 --pr 5 "${numbers[@]}" > /dev/null 2>&1
      posted=4
      ;;
    *) return 1 ;;
  esac
  [ -n "$posted" ] || return 0
  sed -n "s|^curl POST /repos/ownerone/app/issues/$posted/comments ||p" "$dir/log" |
    jq -rs 'map(.body | select(contains("<!-- factory-implement -->"))) | first'
}

finish() {
  echo
  echo "$PASSED passed, $FAILED failed"
  [ "$FAILED" -eq 0 ]
}
