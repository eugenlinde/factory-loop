#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

PO=$ROOT/po
GUARD=$PO/bash-guard.sh
SETTINGS=$PO/.claude/settings.json

guard() {
  OUTPUT=$(jq -cn --arg command "$1" '{session_id: "s", hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $command, description: "d"}}' |
    bash "$GUARD" 2>&1)
  STATUS=$?
}

guard_input() {
  OUTPUT=$(printf '%s' "$1" | bash "$GUARD" 2>&1)
  STATUS=$?
}

accepted() {
  guard "$1"
  [ "$STATUS" -eq 0 ] && [ -z "$OUTPUT" ] || fail "refused ($STATUS, '$OUTPUT'): $1"
}

refused() {
  guard "$1"
  [ "$STATUS" -eq 2 ] || fail "not refused with 2 ($STATUS): $1"
  [ -n "$OUTPUT" ] && [ "$(printf '%s\n' "$OUTPUT" | wc -l | tr -d ' ')" = 1 ] || fail "not one line of reason: '$OUTPUT'"
}

settings_tools() {
  jq -r '.permissions.allow[] | select(startswith("Bash(")) | capture("^Bash\\((?<tool>po-[a-z-]+)(:\\*)?\\)$").tool // "unmatched"' "$SETTINGS" | sort
}

guard_tools() {
  sed -n 's/^ *tools=(\(.*\))$/\1/p' "$GUARD" | tr ' ' '\n' | sort
}

extract_examples() {
  local out=$1
  shift
  awk -v out="$out" '
    function emit(text) { n++; file = out "/" n; printf "%s", text > file; close(file) }
    /^```/ {
      if (fenced) {
        if (block ~ /^po-[a-z]+(-[a-z]+)*( |$)/) emit(block)
        fenced = 0
      } else {
        fenced = 1
        block = ""
        started = 0
      }
      next
    }
    fenced {
      block = started ? block "\n" $0 : $0
      started = 1
      next
    }
    {
      line = $0
      while (match(line, /`po-[a-z]+(-[a-z]+)*( [^`]*)?`/)) {
        emit(substr(line, RSTART + 1, RLENGTH - 2))
        line = substr(line, RSTART + RLENGTH)
      }
    }' "$@"
}

echo "guard.sh"

begin "the guard's tools are exactly the Bash tools settings.json allows"
OUTPUT=$(diff <(guard_tools) <(settings_tools) 2>&1)
STATUS=$?
expect_status 0
[ "$(guard_tools | wc -l | tr -d ' ')" -ge 12 ] || fail "the guard lists fewer than 12 tools"
end

begin "each allowed tool alone is accepted"
for tool in $(settings_tools); do
  accepted "$tool"
done
end

begin "every command example in the PO's instructions is accepted"
examples=$CASE_DIR/examples
mkdir -p "$examples"
extract_examples "$examples" "$PO/CLAUDE.md" "$PO/START.md" "$PO"/.claude/agents/*.md "$PO"/.claude/skills/*/SKILL.md
count=$(find "$examples" -type f | wc -l | tr -d ' ')
[ "$count" -ge 40 ] || fail "only $count examples were found"
grep -lq "<<'EOF'" "$examples"/* || fail "the heredoc example was not found"
for file in "$examples"/*; do
  accepted "$(cat "$file")"
done
end

begin "arguments: single-quoted, double-quoted and bare words"
accepted "po-issue-comment 4 'query=population 2024' \"limit=5\""
accepted "po-issue-close 7 \"A transient upstream error: 502 from api.example.com\""
accepted "po-journal-save 'F02: spec of #5 approved; it is \"right\"'"
accepted "po-read owner 12"
accepted "po-approve 4 F01"
accepted "po-done \"build budget of 40 spent\""
accepted "po-issue-comment 4 a=b,c:d@e%f+g-h_i.j/k"
refused "po-mcp list /mcp"
accepted "po-issue-comment 4 \"\""
accepted "po-issue-comment 4 ''"
accepted "po-issue-open F01 \"Küsimus: rahvaarv … 2024\""
accepted "po-issue-open F01 'Õige vastus «tsitaadiga»'"
end

begin "stdin: a quoted heredoc or a here-string"
accepted $'po-issue-open F01 "Title" <<\'EOF\'\nline one\n$(id) and `id` and ; | & > < ( ) stay text\nEOFX\n EOF\nEOF \nEOF'
accepted $'po-issue-comment 4 <<\'EOF\'\n\nEOF'
accepted "po-close 12 <<< \"the chart reads the wrong table\""
accepted "po-close 12 <<< 'the chart reads the wrong table'"
accepted $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\n'
accepted $'po-wait\n'
end

begin "assignments before the tool are refused"
refused "X=y po-wait"
refused "JOURNAL=/tmp po-approve 4 F01"
refused "GIT_CONFIG_COUNT=1 po-journal-save \"x\""
refused "env X=y po-wait"
refused " po-wait"
refused "BASH_ENV=/po/journal/x po-wait"
end

begin "command separators, pipes and redirections are refused"
refused "po-wait; id"
refused "po-wait && id"
refused "po-wait || id"
refused "po-wait | cat"
refused "po-wait & id"
refused "po-read issue 4 > /tmp/x"
refused "po-read issue 4 >/tmp/x"
refused "po-read issue 4 2>&1"
refused "po-read issue 4 < /etc/passwd"
refused "(po-wait)"
refused "po-wait  "
refused "po-read  issue 4"
end

begin "command substitution is refused in and out of double quotes"
refused "po-issue-comment 4 \"\$(id)\""
refused "po-issue-comment 4 \"\`id\`\""
refused "po-issue-comment 4 \$(id)"
refused "po-issue-comment 4 \`id\`"
refused "po-issue-comment 4 \"\$HOME\""
refused 'po-issue-comment 4 "a\"b"'
refused "po-issue-comment 4 'a'b'"
refused "po-issue-comment 4 x'y'"
refused "po-issue-comment 4 *"
refused "po-issue-comment 4 ~"
end

begin "the first word is a bare allowed tool name"
refused "/opt/loop/bin/po-wait"
refused "bash po-wait"
refused "po-unknown"
refused "po-wai"
refused "po-waits"
refused "./po-wait"
refused "'po-wait'"
refused ""
end

begin "a heredoc needs the quoted EOF delimiter and nothing after its end"
refused $'po-issue-open F01 "T" <<EOF\nbody $(id)\nEOF'
refused $'po-issue-open F01 "T" <<"EOF"\nbody\nEOF'
refused $'po-issue-open F01 "T" <<\'END\'\nbody\nEND'
refused $'po-issue-open F01 "T" <<-\'EOF\'\nbody\nEOF'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\nid'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF; id'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\n\n'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\r\n'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\r'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody\nEOF\nid\nEOF'
refused $'po-issue-open F01 "T" <<\'EOF\'\nbody'
refused "po-issue-open F01 \"T\" <<'EOF'"
refused $'po-issue-open F01 "T" <<\'EOF\' > /tmp/x\nbody\nEOF'
refused $'po-issue-open F01 "T" <<\'EOF\'; id\nbody\nEOF'
refused $'po-issue-open F01 "T" <<\'EOF\'\nEOF'
refused $'po-issue-open F01 "T" <<\'EOF\' <<\'EOF\'\nbody\nEOF\nbody\nEOF'
end

begin "a here-string takes one quoted argument"
refused "po-close 12 <<< reason"
refused "po-close 12 <<< \"a\" \"b\""
refused "po-close 12 <<<\"reason\""
refused "po-close 12 <<< \"\$(id)\""
refused "po-close 12 <<< \"reason\"; id"
end

begin "a newline outside a heredoc is refused"
refused $'po-wait\nid'
refused $'po-issue-comment 4 "a\nb"'
refused $'po-issue-comment 4 \'a\nb\''
refused $'po-wait\n\n'
refused $'po-close 12 <<< "a\nb"'
end

begin "malformed hook input is refused with exit 2"
guard_input '{"tool_input": '
expect_status 2
[ -n "$OUTPUT" ] || fail "no reason"
guard_input ''
expect_status 2
guard_input '{"tool_name": "Bash", "tool_input": {}}'
expect_status 2
guard_input '{"tool_name": "Bash"}'
expect_status 2
guard_input '{"tool_name": "Bash", "tool_input": {"command": 4}}'
expect_status 2
guard_input '[1]'
expect_status 2
guard_input '{"tool_input": {"command": "po-wait\u0000; id"}}'
expect_status 2
end

begin "the guard runs jq only as /usr/bin/jq, and refuses with exit 2 without it"
OUTPUT=$(grep -nE '(^|[^/A-Za-z0-9_.-])jq([^A-Za-z0-9_.-]|$)' "$GUARD" | grep -vF '/usr/bin/jq' | grep -vF '"jq is missing')
expect_output ""
grep -qF '[ -x /usr/bin/jq ] || refuse "jq is missing; every command is refused"' "$GUARD" || fail "the guard does not check /usr/bin/jq"
sed 's#/usr/bin/jq#/nonexistent/jq#g' "$GUARD" > "$CASE_DIR/nojq-guard.sh"
OUTPUT=$(printf '%s' '{"tool_input": {"command": "po-wait"}}' | env -i PATH="$PATH" "$BASH" "$CASE_DIR/nojq-guard.sh" 2>&1)
STATUS=$?
expect_status 2
expect_output_has "jq"
mkdir -p "$CASE_DIR/spy"
printf '#!/bin/sh\nexit 0\n' > "$CASE_DIR/spy/jq"
chmod +x "$CASE_DIR/spy/jq"
OUTPUT=$(printf '%s' '{"tool_input": {"command": "id"}}' | PATH="$CASE_DIR/spy:$PATH" bash "$GUARD" 2>&1)
STATUS=$?
expect_status 2
end

begin "jq runs without the caller's HOME"
mkdir -p "$CASE_DIR/home"
printf 'def x: ;\n' > "$CASE_DIR/home/.jq"
OUTPUT=$(printf '%s' '{"tool_input": {"command": "po-wait"}}' | HOME="$CASE_DIR/home" bash "$GUARD" 2>&1)
STATUS=$?
expect_status 0
end

begin "an internal error is a refusal with exit 2, not a pass"
sed "s/^\\( *\\)tools=(.*)\$/\\1tools=(\"\${undefined_variable}\")/" "$GUARD" > "$CASE_DIR/broken-guard.sh"
grep -qF 'undefined_variable' "$CASE_DIR/broken-guard.sh" || fail "the tools line was not found"
OUTPUT=$(printf '%s' '{"tool_input": {"command": "po-wait"}}' | bash "$CASE_DIR/broken-guard.sh" 2>&1)
STATUS=$?
expect_status 2
[ -n "$OUTPUT" ] || fail "no reason"
end

begin "settings.json runs the guard before every Bash call, by absolute path"
OUTPUT=$(jq -c '.hooks.PreToolUse' "$SETTINGS" 2>&1)
expect_output "[{\"matcher\":\"Bash\",\"hooks\":[{\"type\":\"command\",\"command\":\"/bin/sh -c '/po/bash-guard.sh || exit 2'\"}]}]"
[ -x "$GUARD" ] || fail "the guard is not executable"
head -n 2 "$GUARD" | grep -qx 'set -uo pipefail' || fail "the guard does not set -uo pipefail"
grep -qF "Each Bash call is one tool, its name first" "$PO/CLAUDE.md" || fail "CLAUDE.md does not tell the PO the form of a call"
end

begin "the hook command blocks when the guard is missing or cannot run"
hook=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$SETTINGS")
[ "$hook" = "/bin/sh -c '/po/bash-guard.sh || exit 2'" ] || fail "the hook command is $hook"
run_hook() {
  OUTPUT=$(jq -cn --arg command "$2" '{tool_input: {command: $command}}' | /bin/sh -c "${hook//\/po\/bash-guard.sh/$1}" 2>&1)
  STATUS=$?
}
run_hook "$GUARD" "po-wait"
expect_status 0
run_hook "$GUARD" "X=y po-wait"
expect_status 2
run_hook "$CASE_DIR/missing.sh" "po-wait"
expect_status 2
cp "$GUARD" "$CASE_DIR/plain.sh"
chmod 644 "$CASE_DIR/plain.sh"
run_hook "$CASE_DIR/plain.sh" "po-wait"
expect_status 2
printf '#!/bin/sh\nexit 1\n' > "$CASE_DIR/one.sh"
chmod 755 "$CASE_DIR/one.sh"
run_hook "$CASE_DIR/one.sh" "po-wait"
expect_status 2
end

begin "managed settings hold the PO's whole permission set, the hook and the env, and only managed rules and hooks apply"
MANAGED=$ROOT/images/po/managed-settings.json
MANAGED_MCP=$ROOT/images/po/managed-mcp.json
ABSOLUTE='def abs: if test("^(Edit|Write)\\(journal/") then sub("\\(journal/"; "(//po/journal/") else . end;'
OUTPUT=$(jq -c '.hooks' "$MANAGED" 2>&1)
expect_output "$(jq -c '.hooks' "$SETTINGS")"
OUTPUT=$(jq -c '.env' "$MANAGED" 2>&1)
expect_output "$(jq -c '.env + {BASH_ENV: "", ENV: ""}' "$SETTINGS")"
OUTPUT=$(jq -c '[.allowManagedHooksOnly, .allowManagedPermissionRulesOnly, .permissions.defaultMode, .permissions.disableBypassPermissionsMode]' "$MANAGED" 2>&1)
expect_output '[true,true,"dontAsk","disable"]'
OUTPUT=$(jq -c '.permissions.allow' "$MANAGED" 2>&1)
expect_output "$(jq -c "$ABSOLUTE [.permissions.allow[] | abs]" "$SETTINGS")"
OUTPUT=$(jq -c '.permissions.deny' "$MANAGED" 2>&1)
expect_output "$(jq -c "$ABSOLUTE [.permissions.deny[] | abs]" "$SETTINGS")"
for rule in WebFetch WebSearch 'Edit(//po/journal/events.jsonl)' 'Edit(//po/journal/.git/**)' \
  'Read(//proc/**)' 'Read(~/.claude/**)' 'Read(//run/**)' 'Read(//dev/**)' mcp__playwright__browser_run_code_unsafe; do
  jq -e --arg rule "$rule" '.permissions.deny | index($rule) != null' "$MANAGED" > /dev/null 2>&1 || fail "not denied: $rule"
done
if jq -r '.permissions.allow[], .permissions.deny[]' "$MANAGED" | grep -qE '^(Glob|Grep|Write)\('; then fail "a Glob, Grep or Write rule has a path, which Claude Code ignores: Read and Edit rules cover them"; fi
if jq -r '.permissions.allow[]' "$MANAGED" | grep -qE '^(Edit|Write)\((journal|/[^/])'; then fail "a managed path rule is relative"; fi
OUTPUT=$(jq -c '[keys[], (.permissions | keys[])]' "$MANAGED" 2>&1)
expect_output '["allowManagedHooksOnly","allowManagedPermissionRulesOnly","env","hooks","permissions","allow","defaultMode","deny","disableBypassPermissionsMode"]'
OUTPUT=$(jq -c '.' "$MANAGED_MCP" 2>&1)
expect_output "$(jq -c '.' "$PO/.mcp.json")"
for file in managed-settings.json managed-mcp.json; do
  grep -qx "COPY images/po/$file /etc/claude-code/$file" "$ROOT/images/po/Dockerfile" || fail "the image does not install $file"
  copy_line=$(grep -n "/etc/claude-code/$file" "$ROOT/images/po/Dockerfile" | head -n 1 | cut -d: -f1)
  user_line=$(grep -n '^USER po$' "$ROOT/images/po/Dockerfile" | cut -d: -f1)
  if [ -z "$copy_line" ] || [ -z "$user_line" ] || [ "$copy_line" -gt "$user_line" ]; then fail "$file is not installed as root"; fi
done
if grep -E 'chown|chmod' "$ROOT/images/po/Dockerfile" | grep -q 'claude-code'; then fail "the managed settings are handed to another user"; fi
end

begin "the po image keeps the guard root-owned"
grep -qx 'COPY po /po' "$ROOT/images/po/Dockerfile" || fail "po/ is not copied to /po"
grep -qF 'chown -R root:root /po /opt/loop' "$ROOT/images/po/Dockerfile" || fail "/po is not root's"
grep -qF 'chmod -R go-w /po /opt/loop' "$ROOT/images/po/Dockerfile" || fail "/po is writable by others"
end

finish
