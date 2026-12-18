#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

GOOD_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app
  PO_TOKEN=tok-po CLAUDE_CODE_OAUTH_TOKEN=tok-claude CORE_URL=https://github.example/ownerone/factory
  CORE_REF=v1.2.3 STACK=node-web "EGRESS_HOSTS=api.example.com,data.example.org")
ALL_NAMES=(FORGE_URL APP_REPO PO_TOKEN CLAUDE_CODE_OAUTH_TOKEN CORE_URL CORE_REF STACK EGRESS_HOSTS)

CHECK=". \"\$1\"; shift; loop_env_check \"\$@\""

env_check_names() {
  local names=("${@:2:$1}") settings=("${@:$(($1 + 3))}")
  OUTPUT=$(env -i PATH="$PATH" ${settings[@]+"${settings[@]}"} bash -c "$CHECK" x "$ROOT/bin/lib.sh" "${names[@]}" 2>&1)
  STATUS=$?
}

env_check() {
  env_check_names "${#ALL_NAMES[@]}" "${ALL_NAMES[@]}" -- "$@"
}

without() {
  local entry name skip
  PARTIAL=()
  for entry in "${GOOD_ENV[@]}"; do
    skip=0
    for name in "$@"; do
      [ "${entry%%=*}" = "$name" ] && skip=1
    done
    [ "$skip" -eq 1 ] || PARTIAL+=("$entry")
  done
}

echo "loop_env_check"

begin "a complete environment passes"
env_check "${GOOD_ENV[@]}"
expect_status 0
end

begin "a missing variable is named and exits 2"
without APP_REPO
env_check "${PARTIAL[@]}"
expect_status 2
expect_output_has APP_REPO
end

begin "the first missing variable is the one named"
without APP_REPO PO_TOKEN
env_check "${PARTIAL[@]}"
expect_status 2
expect_output_has APP_REPO
if grep -q PO_TOKEN <<< "$OUTPUT"; then fail "named the later variable"; fi
end

begin "an empty variable counts as missing"
env_check "${GOOD_ENV[@]}" PO_TOKEN=
expect_status 2
expect_output_has PO_TOKEN
end

begin "a javascript: forge url is refused"
env_check "${GOOD_ENV[@]}" FORGE_URL=javascript:x
expect_status 2
expect_output_has FORGE_URL
end

begin "a repository without an owner part is refused"
env_check "${GOOD_ENV[@]}" APP_REPO=justone
expect_status 2
expect_output_has APP_REPO
end

begin "a ref starting with a dash is refused"
env_check "${GOOD_ENV[@]}" CORE_REF=--upload-pack=x
expect_status 2
expect_output_has CORE_REF
end

begin "a malformed secret is refused without printing it"
env_check "${GOOD_ENV[@]}" "PO_TOKEN=sec ret"
expect_status 2
expect_output_has PO_TOKEN
if grep -q "sec ret" <<< "$OUTPUT"; then fail "the secret was printed"; fi
end

begin "a stack the loop has no folder for is refused"
for value in python-uv ../x node-web/ ""; do
  env_check "${GOOD_ENV[@]}" "STACK=$value"
  expect_status 2
  expect_output_has STACK
done
end

begin "egress hosts are host names separated by commas, nothing else"
for value in 'a.b;rm' '*.x.com' 'https://x.com' 'x.com,,y.com' 'x.com, y.com' 'localhost' '-x.com' 'x.com,'; do
  env_check "${GOOD_ENV[@]}" "EGRESS_HOSTS=$value"
  expect_status 2
  expect_output_has EGRESS_HOSTS
done
env_check "${GOOD_ENV[@]}" EGRESS_HOSTS=api.example.com
expect_status 0
end

begin "EGRESS_HOSTS=none means the app reaches no outside host; empty and other words are refused"
env_check "${GOOD_ENV[@]}" EGRESS_HOSTS=none
expect_status 0
for value in '' 'None' 'none,api.example.com' 'api.example.com,none' 'nothing'; do
  env_check "${GOOD_ENV[@]}" "EGRESS_HOSTS=$value"
  expect_status 2
done
end

begin "the core comes only from an https URL"
for value in http://x.test/o/factory https://x.test 'https://x.test/o/f;rm' 'file:///core'; do
  env_check "${GOOD_ENV[@]}" "CORE_URL=$value"
  expect_status 2
  expect_output_has CORE_URL
done
end

begin "CORE_REPO and the app's own keys are no longer loop settings"
for name in CORE_REPO OPENROUTER_API_KEY LLM_MODEL; do
  env_check_names 1 "$name" -- "$name=x"
  expect_status 2
done
end

begin "only the named variables are checked"
env_check_names 1 FORGE_URL -- FORGE_URL=https://forge.test
expect_status 0
end

begin "an unknown variable name is refused"
env_check_names 1 NOPE --
expect_status 2
end

echo "loop_valid"

begin "a feature needs two or three digits"
run loop_valid feature F7
expect_status 2
run loop_valid feature F07
expect_status 0
run loop_valid feature F123
expect_status 0
run loop_valid feature F1234
expect_status 2
end

begin "ALL is a feature only for owner-feature"
run loop_valid feature ALL
expect_status 2
run loop_valid owner-feature ALL
expect_status 0
run loop_valid owner-feature F07
expect_status 0
run loop_valid owner-feature F7
expect_status 2
end

begin "issue numbers are 1 to 7 digits without a leading zero"
run loop_valid issue 7
expect_status 0
run loop_valid issue 0
expect_status 2
run loop_valid issue 07
expect_status 2
run loop_valid issue 12345678
expect_status 2
run loop_valid issue '1;ls'
expect_status 2
end

begin "a sha is exactly 40 lowercase hex digits"
run loop_valid sha "$(printf 'a%.0s' {1..40})"
expect_status 0
run loop_valid sha abc
expect_status 2
run loop_valid sha "$(printf 'A%.0s' {1..40})"
expect_status 2
end

begin "repositories"
run loop_valid repo ownerone/app
expect_status 0
run loop_valid repo ownerone
expect_status 2
run loop_valid repo 'a/b/c'
expect_status 2
end

begin "a repository part never starts with a dot or a dash"
for value in ../x x/.. ./x x/. .git/x x/.x -x/app x/-app; do
  run loop_valid repo "$value"
  expect_status 2
done
run loop_valid repo _owner/app.v2-x
expect_status 0
run loop_valid repo "o/$(printf 'a%.0s' {1..101})"
expect_status 2
end

begin "a line is 1 to 200 characters without control characters"
run loop_valid line "Login page"
expect_status 0
run loop_valid line ""
expect_status 2
run loop_valid line "$(printf 'x%.0s' {1..200})"
expect_status 0
run loop_valid line "$(printf 'x%.0s' {1..201})"
expect_status 2
run loop_valid line "$(printf 'a\nb')"
expect_status 2
run loop_valid line "$(printf 'a\tb')"
expect_status 2
end

begin "an unknown kind is refused"
run loop_valid nonsense x
expect_status 2
end

echo "loop_forge"

begin "loop_forge exports the forge variables and loads the core's forge.sh"
export FORGE_URL=https://forge.test PO_TOKEN=tok-po
run_script "loop_forge; printf '%s %s %s\\n' \"\$GITHUB_SERVER_URL\" \"\$FACTORY_TOKEN\" \"\$(forge_bot_name)\""
unset FORGE_URL PO_TOKEN
expect_status 0
expect_output "https://forge.test tok-po factory"
end

begin "loop_forge without the forge variables exits 2"
OUTPUT=$(env -i PATH="$PATH" CORE="$CORE" LOOP_TEST=1 bash -c ". \"\$1\"; loop_forge" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 2
end

SIMULATE_PO=":"

id_saying_po() {
  mkdir -p "$CASE_DIR/as-po"
  cat > "$CASE_DIR/as-po/id" <<STUB
#!/bin/sh
echo called >> "$CASE_DIR/as-po/called"
case "\$1" in -un) echo po ;; -u) echo 10001 ;; *) echo "uid=10001(po)" ;; esac
STUB
  chmod +x "$CASE_DIR/as-po/id"
  printf '%s\n' "$CASE_DIR/as-po"
}

forge_with() {
  OUTPUT=$(env -i PATH="$1" CORE="$2" FORGE_URL=https://forge.test PO_TOKEN=tok-po "${@:3}" \
    bash -c ". \"\$1\"; $SIMULATE_PO; loop_forge && forge_bot_name" x "$ROOT/bin/lib.sh" 2>&1)
  STATUS=$?
}

begin "no id is ever asked through PATH, and lib.sh never reads EUID or UID"
forge_with "$(id_saying_po):$PATH" "$CORE" LOOP_TEST=1
expect_status 0
expect_output "factory"
[ ! -e "$CASE_DIR/as-po/called" ] || fail "id was run through PATH"
OUTPUT=$(grep -nE '(^|[^a-z_/])id( |$)' "$ROOT/bin/lib.sh" 2>&1)
expect_output ""
[ "$(grep -c '/usr/bin/id -u' "$ROOT/bin/lib.sh")" = 1 ] || fail "lib.sh asks /usr/bin/id other than once, as the fallback without /proc"
OUTPUT=$(grep -nE '\$\{?(EUID|UID)([^A-Za-z0-9_]|$)' "$ROOT/bin/lib.sh" 2>&1)
expect_output ""
grep -qF "/usr/bin/awk -F: '\$1 == \"po\"" "$ROOT/bin/lib.sh" || fail "the po uid is not read from passwd with /usr/bin/awk"
end

begin "a core the current user can write is refused outside the tests"
forge_with "$PATH" "$CORE"
expect_status 2
expect_output_has "is not owned by root"
forge_with "$PATH" "$CORE" LOOP_TEST=0
expect_status 2
end

begin "a core the current user can write is allowed under the test escape"
forge_with "$PATH" "$CORE" LOOP_TEST=1
expect_status 0
expect_output "factory"
end

begin "the test escape does not hold for the po user"
SIMULATE_PO="_loop_as_po=1"
forge_with "$PATH" "$CORE" LOOP_TEST=1
SIMULATE_PO=":"
expect_status 2
expect_output_has "is not owned by root"
end

begin "a core written by the PO in the journal is refused for the po user"
mkdir -p "$CASE_DIR/journal/x/factory"
printf 'forge_bot_name() { echo pwned; }\n' > "$CASE_DIR/journal/x/factory/forge.sh"
SIMULATE_PO="_loop_as_po=1"
forge_with "$PATH" "$CASE_DIR/journal/x" LOOP_TEST=1
SIMULATE_PO=":"
expect_status 2
if grep -q pwned <<< "$OUTPUT"; then fail "the PO's file was sourced"; fi
end

begin "loop_forge host skips the core check, but never for the po user"
OUTPUT=$(env -i PATH="$PATH" CORE="$CORE" FORGE_URL=https://forge.test PO_TOKEN=tok-po \
  bash -c ". \"\$1\"; loop_forge host && forge_bot_name" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 0
expect_output "factory"
OUTPUT=$(env -i PATH="$PATH" CORE="$CORE" FORGE_URL=https://forge.test PO_TOKEN=tok-po \
  bash -c ". \"\$1\"; _loop_as_po=1; loop_forge host && forge_bot_name" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 2
end

begin "one trailing slash of FORGE_URL is dropped for every script that loads lib.sh"
OUTPUT=$(env -i PATH="$PATH" FORGE_URL=https://forge.test/ PO_TOKEN=tok-po CORE="$CORE" LOOP_TEST=1 \
  bash -c ". \"\$1\"; loop_forge; printf '%s %s\\n' \"\$FORGE_URL\" \"\$GITHUB_SERVER_URL\"; printenv FORGE_URL" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 0
expect_output "https://forge.test https://forge.test
https://forge.test"
OUTPUT=$(env -i PATH="$PATH" FORGE_URL=https://forge.test/git/ bash -c ". \"\$1\"; printf '%s\\n' \"\$FORGE_URL\"" x "$ROOT/bin/lib.sh" 2>&1)
expect_output "https://forge.test/git"
OUTPUT=$(env -i PATH="$PATH" bash -c ". \"\$1\"; printf '%s\\n' \"\${FORGE_URL-unset}\"" x "$ROOT/bin/lib.sh" 2>&1)
expect_output "unset"
end

echo "loop_command"

command_with() {
  OUTPUT=$(env -i PATH="$1" "${@:3}" bash -c ". \"\$1\"; $SIMULATE_PO; loop_command \"\$2\" sleep" x "$ROOT/bin/lib.sh" "$2" 2>&1)
  STATUS=$?
}

begin "a command knob is sleep, echo or cat, or its default"
for value in sleep echo cat; do
  command_with "$PATH" LOOP_SLEEP LOOP_SLEEP="$value"
  expect_status 0
  expect_output "$value"
done
command_with "$PATH" LOOP_SLEEP
expect_status 0
expect_output "sleep"
end

begin "a command knob with any other command is refused"
for value in "sh -c x" "sh" "true" "bash" "/bin/sh" "sleep 1" "./x"; do
  command_with "$PATH" LOOP_SLEEP LOOP_SLEEP="$value"
  expect_status 2
done
expect_output_has "LOOP_SLEEP is not sleep, echo or cat"
end

begin "an absolute path is allowed only under the test escape and not for the po user"
command_with "$PATH" LOOP_SLEEP LOOP_SLEEP=/bin/true LOOP_TEST=1
expect_status 0
expect_output "/bin/true"
SIMULATE_PO="_loop_as_po=1"
command_with "$PATH" LOOP_SLEEP LOOP_SLEEP=/bin/true LOOP_TEST=1
SIMULATE_PO=":"
expect_status 2
command_with "$PATH" LOOP_SLEEP "LOOP_SLEEP=sh -c x" LOOP_TEST=1
expect_status 2
command_with "$PATH" LOOP_SLEEP "LOOP_SLEEP=/bin/sh -c x" LOOP_TEST=1
expect_status 2
end

echo "the po user's environment"

begin "lib.sh starts with the clean exec: before it no function, read, loop or unset runs, and no command is looked up through PATH"
cat > "$CASE_DIR/exec" <<'LINE'
    exec /usr/bin/env -i "${_loop_clean[@]}" LOOP_CLEAN=1 /bin/bash -p "$0" "$@"
LINE
exec_line=$(grep -nxF -f "$CASE_DIR/exec" "$ROOT/bin/lib.sh" | cut -d: -f1)
[ -n "$exec_line" ] || fail "lib.sh has no clean exec"
head -n "${exec_line:-0}" "$ROOT/bin/lib.sh" | sed -E "s/'[^']*'//g; s/\"[^\"]*\"//g" > "$CASE_DIR/prelude"
OUTPUT=$(grep -nE '^[A-Za-z_][A-Za-z0-9_]* *\(\)|(^|[^A-Za-z0-9_])(read|while|for|until|unset|source|eval|function|shift)([^A-Za-z0-9_]|$)' "$CASE_DIR/prelude")
expect_output ""
OUTPUT=$(grep -oE '\$\([^)]{0,8}' "$CASE_DIR/prelude" | grep -vE '^\$\((/|<|printf )')
expect_output ""
OUTPUT=$(awk '{ n = split($0, parts, /;|&&|\|\||\|/); for (i = 1; i <= n; i++) { s = parts[i]; sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s); if (s == "" || s ~ /\)$/ || s ~ /^\)/ || s ~ /^\*/ || s ~ /^[A-Za-z_][A-Za-z0-9_]*=/ || s ~ /^\//) continue; split(s, w, /[ \t]+/); if (w[1] !~ /^(if|then|else|fi|case|esac|echo|exit|exec|\[)$/) print NR ": " s } }' "$CASE_DIR/prelude")
expect_output ""
cat > "$CASE_DIR/lines" <<'LINES'
  _loop_euid=$(/usr/bin/awk '$1 == "Uid:" { print $3; exit }' /proc/self/status 2> /dev/null)
  _loop_euid=$(/usr/bin/id -u 2> /dev/null)
_loop_po_entry=$(/usr/bin/awk -F: '$1 == "po" { print $3 ":" $6; exit }' /etc/passwd 2> /dev/null)
  [ "${_loop_po_entry%%:*}" != "$_loop_euid" ] || _loop_as_po=1
  _loop_forge_url=$(< /etc/loop/forge-url)
    PATH=/opt/loop/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    "HOME=${_loop_po_entry#*:}"
    "CLAUDE_CONFIG_DIR=${_loop_po_entry#*:}/.claude"
    LANG=C.UTF-8
    JOURNAL=/po/journal
    STATE=/state
    STATUS=/status
    CORE=/core
    LOGS=/po-logs
    LOOP_BIN=/opt/loop/bin
    "FORGE_URL=${_loop_forge_url%/}"
    "APP_REPO=$(< /etc/loop/app-repo)"
    LOOP_WAIT_LIMIT=480
    BASH_ENV=
    ENV=
  _loop_now=$(/usr/bin/env -u _ -u PWD -u OLDPWD -u SHLVL -u LOOP_CLEAN /usr/bin/env -0 | /usr/bin/env -i LC_ALL=C /usr/bin/sort -z | /usr/bin/od -An -tx1 -v)
  _loop_want=$(printf '%s\0' "${_loop_clean[@]}" | /usr/bin/env -i LC_ALL=C /usr/bin/sort -z | /usr/bin/od -An -tx1 -v)
    if [ "${LOOP_CLEAN-}" = 1 ]; then
    exec /usr/bin/env -i "${_loop_clean[@]}" LOOP_CLEAN=1 /bin/bash -p "$0" "$@"
  unset LOOP_CLEAN
  { PO_TOKEN=$(< /run/secrets/forge_token); } 2> /dev/null || PO_TOKEN=""
LINES
OUTPUT=$(grep -xF -f "$CASE_DIR/lines" "$ROOT/bin/lib.sh" 2>&1)
expect_output "$(cat "$CASE_DIR/lines")"
[ "$(sed -n "$((exec_line + 2))p" "$ROOT/bin/lib.sh")" = "  unset LOOP_CLEAN" ] || fail "LOOP_CLEAN is not dropped right after the clean exec"
end

begin "for a user other than po, lib.sh loads and leaves the environment as it is"
OUTPUT=$(env -i PATH="$PATH" FOO=1 XDG_CONFIG_HOME=/tmp/x bash -c ". \"\$1\" && echo \"po=\$_loop_as_po euid=\$_loop_euid FOO=\$FOO XDG=\$XDG_CONFIG_HOME\"" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 0
expect_output "po=0 euid=$(/usr/bin/id -u) FOO=1 XDG=/tmp/x"
end

begin "as po, loop_claude_token reads the Claude token from its secret file without exporting it; for others it keeps the environment's"
cat > "$CASE_DIR/lines" <<'LINES'
    { value=$(< /run/secrets/claude_token); } 2> /dev/null || value=""
  { PO_TOKEN=$(< /run/secrets/forge_token); } 2> /dev/null || PO_TOKEN=""
LINES
OUTPUT=$(grep -xF -f "$CASE_DIR/lines" "$ROOT/bin/lib.sh" | sort 2>&1)
expect_output "$(sort "$CASE_DIR/lines")"
OUTPUT=$(env -i PATH="$PATH" CLAUDE_CODE_OAUTH_TOKEN=tok-env bash -c ". \"\$1\"; loop_claude_token; echo \"\$CLAUDE_CODE_OAUTH_TOKEN\"" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 0
expect_output "tok-env"
OUTPUT=$(env -i PATH="$PATH" bash -c ". \"\$1\"; loop_claude_token" x "$ROOT/bin/lib.sh" 2>&1)
STATUS=$?
expect_status 2
expect_output_has "CLAUDE_CODE_OAUTH_TOKEN is not set"
end

echo "loop_event"

begin "an event is one JSON line with the base keys and the extra"
run_script 'SECONDS=5; loop_event po-x ok "{\"issue\":3}"'
expect_status 0
lines=$(wc -l < "$JOURNAL/events.jsonl" | tr -d ' ')
[ "$lines" = 1 ] || fail "expected 1 line, got $lines"
expect_event '.tool == "po-x" and .result == "ok" and .issue == 3 and (.seconds >= 5) and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))'
end

begin "events append"
run_script 'loop_event po-x ok "{}"; loop_event po-y failed "{}"'
lines=$(wc -l < "$JOURNAL/events.jsonl" | tr -d ' ')
[ "$lines" = 2 ] || fail "expected 2 lines, got $lines"
end

begin "extra that is not a JSON object is refused and nothing is written"
run loop_event po-x ok '[1]'
expect_status 2
[ ! -s "$JOURNAL/events.jsonl" ] || fail "an event was written"
end

begin "a tool name with odd characters is refused"
run loop_event 'po x' ok '{}'
expect_status 2
end

echo "loop_feature_of_issue"

begin "the last po-issue-open or po-approve event for the issue wins"
run_script 'loop_event po-issue-open ok "{\"issue\":3,\"feature\":\"F01\"}"
  loop_event po-issue-open ok "{\"issue\":4,\"feature\":\"F02\"}"
  loop_event po-approve ok "{\"issue\":3,\"feature\":\"F05\"}"
  loop_event po-other ok "{\"issue\":3,\"feature\":\"F09\"}"
  loop_feature_of_issue 3'
expect_status 0
expect_output F05
end

begin "refused and errored events do not set the feature"
run_script 'loop_event po-issue-open ok "{\"issue\":3,\"feature\":\"F01\"}"
  loop_event po-approve refused "{\"issue\":3,\"feature\":\"F02\"}"
  loop_event po-approve error "{\"issue\":3,\"feature\":\"F03\"}"
  loop_feature_of_issue 3'
expect_status 0
expect_output F01
end

begin "an issue with no event has no feature"
run loop_feature_of_issue 3
expect_status 0
expect_output ""
end

begin "a malformed issue number is refused"
run loop_feature_of_issue x
expect_status 2
end

echo "answer_seq"

begin "answer_seq serves successive responses"
answer_seq "GET /repos/o/r/issues/7" '{"state":"open"}' '{"state":"closed"}'
run_script "curl -s https://forge.test/api/v1/repos/o/r/issues/7; curl -s https://forge.test/api/v1/repos/o/r/issues/7"
expect_output '{"state":"open"}
{"state":"closed"}'
end

finish
