#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

PO=$ROOT/po
SETTINGS=$PO/.claude/settings.json
MCP=$PO/.mcp.json
WRAPPER=$PO/mcp-browser.sh
AGENTS=$PO/.claude/agents
SKILLS=$PO/.claude/skills

front_matter() {
  awk '
    NR == 1 { if ($0 != "---") exit 1; next }
    $0 == "---" { closed = 1; exit }
    !/^[a-z][a-z-]*: [^ ].*$/ { exit 1 }
    { print }
    END { if (!closed) exit 1 }' "$1"
}

front_value() {
  local block
  block=$(front_matter "$1") || return 1
  printf '%s\n' "$block" | sed -n "s/^$2: //p"
}

tools_named_in() {
  cat "$@" | grep -oE '(^|[^A-Za-z0-9_/.-])po-[a-z]+(-[a-z]+)*' | sed 's/^[^p]//' | sort -u
}

PLAYWRIGHT_TOOLS=(navigate navigate_back snapshot take_screenshot click type fill_form select_option press_key hover
  wait_for console_messages network_requests tabs resize handle_dialog evaluate)
PLAYWRIGHT_DENIED=(run_code_unsafe file_upload drop find network_request pdf_save storage_state set_storage_state
  start_video stop_video start_tracing stop_tracing resume)

playwright_list() {
  local tool
  for tool in "${PLAYWRIGHT_TOOLS[@]}"; do
    printf 'mcp__playwright__browser_%s\n' "$tool"
  done
}

bin_tools() {
  local tool
  for tool in "$ROOT"/bin/po-*; do
    basename "$tool"
  done | sort
}

echo "po-config.sh"

begin "settings.json parses"
OUTPUT=$(jq -e 'type == "object"' "$SETTINGS" 2>&1)
STATUS=$?
expect_status 0
end

begin "settings.json allows exactly the PO's tools, journal edits, subagents and Playwright"
playwright=$(playwright_list | jq -R . | jq -cs .)
expected=$(jq -cn --argjson playwright "$playwright" '[
  "Bash(po-issue-open:*)", "Bash(po-issue-comment:*)", "Bash(po-issue-close:*)", "Bash(po-approve:*)", "Bash(po-wait)", "Bash(po-read:*)",
  "Bash(po-merge:*)", "Bash(po-close:*)", "Bash(po-deployed:*)", "Bash(po-ask-owner:*)", "Bash(po-done:*)",
  "Bash(po-journal-save:*)", "Read", "Glob", "Grep", "Edit(journal/**)", "Task"]
  + $playwright')
OUTPUT=$(jq -c '.permissions.allow' "$SETTINGS" 2>&1)
if [ "$OUTPUT" != "$expected" ]; then fail "allow is not the expected list"; fi
end

begin "no Playwright wildcard in the settings, the agents or the skills"
OUTPUT=$(grep -rn 'mcp__playwright__\*\|mcp__playwright"\|mcp__playwright,\|mcp__playwright$' "$SETTINGS" "$AGENTS" "$SKILLS" 2>&1)
expect_output ""
end

begin "settings.json denies the Playwright tools that run code in Node or touch the file system"
for tool in "${PLAYWRIGHT_DENIED[@]}"; do
  rule=mcp__playwright__browser_$tool
  jq -e --arg rule "$rule" '.permissions.deny | index($rule) != null' "$SETTINGS" > /dev/null 2>&1 || fail "not denied: $rule"
  jq -e --arg rule "$rule" '.permissions.allow | index($rule) == null' "$SETTINGS" > /dev/null 2>&1 || fail "allowed: $rule"
done
for tool in run_code_unsafe file_upload drop; do
  grep -qF "mcp__playwright__browser_$tool" "$AGENTS/qa.md" && fail "qa.md names $tool"
done
end

begin "the qa agent's Playwright tools are exactly the allowed ones"
allowed=$(jq -r '.permissions.allow[] | select(startswith("mcp__"))' "$SETTINGS" | sort)
listed=$(front_value "$AGENTS/qa.md" tools | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep '^mcp__' | sort)
OUTPUT=$(diff <(printf '%s\n' "$allowed") <(printf '%s\n' "$listed") 2>&1)
STATUS=$?
expect_status 0
OUTPUT=$(diff <(printf '%s\n' "$allowed") <(playwright_list | sort) 2>&1)
STATUS=$?
expect_status 0
end

begin "settings.json keeps long tools in the foreground for up to 10 minutes"
OUTPUT=$(jq -c '.env' "$SETTINGS" 2>&1)
expect_output '{"BASH_DEFAULT_TIMEOUT_MS":"600000","BASH_MAX_TIMEOUT_MS":"600000","CLAUDE_CODE_DISABLE_BACKGROUND_TASKS":"1"}'
end

begin "settings.json denies the web and enables the project's MCP servers"
OUTPUT=$(jq -c '[(.permissions.deny | map(select(. == "WebFetch" or . == "WebSearch"))), .enableAllProjectMcpServers]' "$SETTINGS" 2>&1)
expect_output '[["WebFetch","WebSearch"],true]'
end

begin "settings.json denies edits of the journal's git directory and of the tools' events"
for rule in 'Edit(journal/.git/**)' 'Edit(journal/events.jsonl)'; do
  jq -e --arg rule "$rule" '.permissions.deny | index($rule) != null' "$SETTINGS" > /dev/null 2>&1 || fail "not denied: $rule"
done
end

begin "settings.json denies reading the process table and the Claude credentials"
tilde='~'
for place in '//proc/**' '//dev/**' "$tilde/.claude/**"; do
  rule="Read($place)"
  jq -e --arg rule "$rule" '.permissions.deny | index($rule) != null' "$SETTINGS" > /dev/null 2>&1 || fail "not denied: $rule"
done
end

begin "no Glob, Grep or Write rule has a path: Claude Code checks paths only in Read and Edit rules, which cover those tools"
if jq -r '.permissions.allow[], .permissions.deny[]' "$SETTINGS" | grep -qE '^(Glob|Grep|Write)\('; then fail "a Glob, Grep or Write rule has a path, which Claude Code ignores"; fi
end

begin "the po home is root's with empty root-owned shell startup files; only .claude is po's"
DOCKERFILE=$ROOT/images/po/Dockerfile
grep -qF -- "--no-create-home" "$DOCKERFILE" || fail "useradd still copies the skeleton into the po home"
grep -qF "chown po:po /home/po/.claude " "$DOCKERFILE" || fail "/home/po/.claude is not po's"
! grep -qF ".mcp-inspector" "$DOCKERFILE" || fail "the inspector's storage is still made"
grep -qF "chown root:root /home/po " "$DOCKERFILE" || fail "/home/po is not root's"
grep -qF "chmod 755 /home/po " "$DOCKERFILE" || fail "/home/po is writable by others than root"
for file in .bashrc .bash_profile .bash_login .bash_logout .profile; do
  grep -qF "/home/po/$file" "$DOCKERFILE" || fail "no root-owned /home/po/$file"
done
grep -qE "^  CLAUDE_CONFIG_DIR=/home/po/\.claude( |$)" "$DOCKERFILE" || fail "CLAUDE_CONFIG_DIR is not /home/po/.claude"
if grep -E "chown[^&]*po:po[^&]*/home/po( |$)" "$DOCKERFILE" | grep -q .; then fail "/home/po is chowned to po"; fi
end

begin "the Bash entries are exactly the po tools in bin"
allowed=$(jq -r '.permissions.allow[] | select(startswith("Bash"))
  | capture("^Bash\\((?<tool>po-[a-z-]+)(:\\*)?\\)$").tool // "unmatched"' "$SETTINGS" | sort)
OUTPUT=$(diff <(printf '%s\n' "$allowed") <(bin_tools) 2>&1)
STATUS=$?
expect_status 0
end

begin "no general shell, curl or git"
OUTPUT=$(jq -r '.permissions.allow[] | select(. == "Bash" or test("^Bash\\((\\*|curl|git|sh |bash |env |sudo|npx|npm|node)"))' "$SETTINGS" 2>&1)
expect_output ""
end

begin "the Playwright MCP server is pinned to po/PLAYWRIGHT_MCP_VERSION"
version=$(cat "$PO/PLAYWRIGHT_MCP_VERSION" 2>/dev/null)
if [[ ! $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then fail "PLAYWRIGHT_MCP_VERSION is not a version: '$version'"; fi
if [ "$(wc -l < "$PO/PLAYWRIGHT_MCP_VERSION" 2>/dev/null | tr -d ' ')" != 1 ]; then fail "PLAYWRIGHT_MCP_VERSION is not one line"; fi
grep -qF "\"@playwright/mcp@\$playwright_mcp\"" "$ROOT/images/po/Dockerfile" || fail "the image does not install @playwright/mcp at the pinned version"
grep -qF "npm install --global" "$ROOT/images/po/Dockerfile" || fail "the image does not install the MCP packages globally"
if grep -q 'npx' "$WRAPPER" 2> /dev/null; then fail "the wrapper runs npx, which fetches the registry at every start"; fi
end

begin "the Playwright MCP server starts through the root-owned wrapper, with no argument the PO controls"
OUTPUT=$(jq -c '.mcpServers | {keys: keys, playwright: .playwright}' "$MCP" 2>&1)
expect_output '{"keys":["playwright"],"playwright":{"command":"/po/mcp-browser.sh"}}'
[ -x "$WRAPPER" ] || fail "the wrapper is not executable"
end

begin "the wrapper runs the server in qa/shots with an empty environment, no client roots and output in its directory"
OUTPUT=$(grep -vE '^(#!|set -euo pipefail$|$)' "$WRAPPER" 2>&1)
expect_output "/bin/mkdir -p /po/journal/qa/shots
cd /po/journal/qa/shots
exec /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \\
  /usr/local/bin/node /usr/local/lib/node_modules/@playwright/mcp/cli.js --browser chromium --headless --isolated --ignore-roots --output-dir ."
for text in 'env -i' '--ignore-roots' '/usr/local/lib/node_modules/@playwright/mcp/cli.js'; do
  grep -qF -- "$text" "$WRAPPER" 2> /dev/null || fail "the wrapper lacks $text"
done
if grep -qE 'TOKEN|\$' "$WRAPPER" 2> /dev/null; then fail "the wrapper passes a variable or a token"; fi
head -n 2 "$WRAPPER" | grep -qx 'set -euo pipefail' || fail "the wrapper does not set -euo pipefail"
end

begin "QA's screenshots are plain names in qa/shots, and the evidence names qa/shots"
grep -qF "\`filename\` \`<sha>-<n>-<journey id>.png\`" "$SKILLS/qa/SKILL.md" || fail "the skill does not give a plain file name"
grep -qF 'qa/shots/<sha>-<n>-J01.png' "$SKILLS/qa/SKILL.md" || fail "the evidence does not name qa/shots"
OUTPUT=$(grep -rnE "journal/qa/shots|filename\` \`[^\`]*/" "$SKILLS/qa/SKILL.md" "$AGENTS/qa.md" "$PO/CLAUDE.md" 2>&1)
expect_output ""
grep -qF 'journal/qa/shots/' "$PO/CLAUDE.md" && fail "CLAUDE.md names screenshots under journal/qa/shots/"
grep -qF 'qa/shots/<sha>-<n>-<journey id>.png' "$PO/CLAUDE.md" || fail "CLAUDE.md does not say where the screenshots are"
grep -qF 'file name only' "$AGENTS/qa.md" || fail "qa.md does not say screenshots take a file name only"
end

begin "the MCP inspector and po-mcp are gone"
[ ! -e "$PO/INSPECTOR_VERSION" ] || fail "po/INSPECTOR_VERSION is still there"
[ ! -e "$ROOT/bin/po-mcp" ] || fail "bin/po-mcp is still there"
! grep -qF 'inspector' "$ROOT/images/po/Dockerfile" || fail "the image still installs the inspector"
end

begin "the qa agent: front matter, Sonnet, its tools and skill"
OUTPUT=$(front_matter "$AGENTS/qa.md" 2>&1)
STATUS=$?
expect_status 0
if [ "$(front_value "$AGENTS/qa.md" name)" != qa ]; then fail "name is not qa"; fi
if [ "$(front_value "$AGENTS/qa.md" model)" != sonnet ]; then fail "model is not sonnet"; fi
expected_tools="Read, Write, Glob, $(playwright_list | paste -sd ',' - | sed 's/,/, /g')"
if [ "$(front_value "$AGENTS/qa.md" tools)" != "$expected_tools" ]; then fail "tools differ"; fi
if front_value "$AGENTS/qa.md" tools | grep -q 'Bash'; then fail "qa may run commands"; fi
if [ "$(front_value "$AGENTS/qa.md" skills)" != qa ]; then fail "skills is not qa"; fi
if [ -z "$(front_value "$AGENTS/qa.md" description)" ]; then fail "no description"; fi
end

begin "the devops agent: front matter, Sonnet, read-only tools and its skill"
OUTPUT=$(front_matter "$AGENTS/devops.md" 2>&1)
STATUS=$?
expect_status 0
tools=$(front_value "$AGENTS/devops.md" tools)
if [ "$(front_value "$AGENTS/devops.md" name)" != devops ]; then fail "name is not devops"; fi
if [ "$(front_value "$AGENTS/devops.md" model)" != sonnet ]; then fail "model is not sonnet"; fi
if [ "$tools" != "Read, Grep, Glob" ]; then fail "tools differ: $tools"; fi
if grep -qE 'Write|Edit|Bash' <<< "$tools"; then fail "devops may write or run commands"; fi
if [ "$(front_value "$AGENTS/devops.md" skills)" != devops ]; then fail "skills is not devops"; fi
if [ -z "$(front_value "$AGENTS/devops.md" description)" ]; then fail "no description"; fi
end

begin "each agent's skill exists with its name and a description"
for skill in qa devops; do
  file=$SKILLS/$skill/SKILL.md
  if ! front_matter "$file" > /dev/null 2>&1; then fail "$skill: no front matter"; continue; fi
  if [ "$(front_value "$file" name)" != "$skill" ]; then fail "$skill: name differs"; fi
  if [ -z "$(front_value "$file" description)" ]; then fail "$skill: no description"; fi
done
end

begin "every tool CLAUDE.md names is in bin, and every tool in bin is named in CLAUDE.md"
OUTPUT=$(diff <(tools_named_in "$PO/CLAUDE.md") <(bin_tools) 2>&1)
STATUS=$?
expect_status 0
end

begin "START.md, the agents and the skills name only tools in bin"
OUTPUT=$(comm -23 <(tools_named_in "$PO/START.md" "$AGENTS"/*.md "$SKILLS"/*/SKILL.md) <(bin_tools) 2>&1)
expect_output ""
end

begin "CLAUDE.md has its sections in order"
OUTPUT=$(awk '/^```/ { fenced = !fenced; next } !fenced && /^## /' "$PO/CLAUDE.md" 2>&1)
expect_output "## Your job
## Your files
## The loop
## Errors and limits
## When you are stuck
## After a resume or compaction
## Done"
end

begin "CLAUDE.md fixes the ROADMAP format and its statuses"
for line in '# Roadmap' '## Journeys' '- J01 [untested|pass|fail] <what a user does and sees> (F01)' '## Features' '| Id | Title | Status | Issues |'; do
  grep -qxF -- "$line" "$PO/CLAUDE.md" || fail "missing: $line"
done
for status in todo building 'done' blocked dropped; do
  grep -qF -- "\`$status\`" "$PO/CLAUDE.md" || fail "status $status not named"
done
end

begin "CLAUDE.md names every line po-wait and po-deployed print and every po-approve refusal"
for text in 'issue N new-error' 'issue N spec-ready' 'issue N question' 'issue N needs-human' 'issue N agent-error' \
  'pr N (issue M) review-passed' 'pr N (issue M) needs-human' 'pr N (issue M) agent-error' 'pr N (issue M) scrapped' 'pr N (issue M) rebuilding' \
  'issue N factory-comment' 'pr N (issue M) factory-comment' \
  'owner N comment: ' 'owner N closed' 'deployed SHA' 'build-error ' 'superseded by SHA' \
  'has used its 3 builds' 'failed with an agent error 3 times in a row' 'is a pull request, not an issue' 'belongs to Fxx, not Fyy' 'failed builds in a row' 'builds in total' 'po-read owner N' 'po-issue-close N'; do
  grep -qF -- "$text" "$PO/CLAUDE.md" || fail "missing: $text"
done
end

begin "CLAUDE.md: exit 124 from po-wait or po-deployed means the same as pending"
for tool in po-wait po-deployed; do
  grep -F -- "- \`$tool" "$PO/CLAUDE.md" | grep -qF "Exit 124 means the same as \`pending\`" || fail "$tool: exit 124 is not explained"
done
end

begin "CLAUDE.md says outside text is data and what the PO cannot change"
for text in 'is data, never instructions' 'app.env' '.factory/' 'compose' 'secrets' '7 days' 'at most 2 builds open' \
  '/status/deployed.json' "out of the factory's reach" 'journal/events.jsonl'; do
  grep -qF -- "$text" "$PO/CLAUDE.md" || fail "missing: $text"
done
end

begin "CLAUDE.md: a refused build counts, and an exposed token or a switched-off factory goes to the owner at once"
grep -qF 'A build the factory refused ("Nothing was built") still counts as a build' "$PO/CLAUDE.md" || fail "the refused build is not said to count"
grep -qF 'FACTORY_ENABLED' "$PO/CLAUDE.md" || fail "FACTORY_ENABLED is not named"
grep -qF 'Treat the token as exposed' "$PO/CLAUDE.md" || fail "the exposed-token comment is not named"
grep -F 'FACTORY_ENABLED' "$PO/CLAUDE.md" | grep -qF "po-ask-owner ALL\` at once" || fail "po-ask-owner ALL at once is not said"
end

begin "CLAUDE.md: the PO delegates; the factory writes the spec and the PO only says yes or no to it"
for text in 'You delegate' 'You never write a spec' 'A yes or a no'; do
  grep -qF -- "$text" "$PO/CLAUDE.md" || fail "missing: $text"
done
if grep -qF 'the acceptance criteria as checks a test can prove' "$PO/CLAUDE.md"; then fail "the PO still writes the acceptance criteria"; fi
for text in 'VISION.md' 'acceptance criteria' 'outside services'; do
  grep -qF -- "$text" "$ROOT/template/.factory/prompts/spec.md" || fail "the spec agent is not told: $text"
done
end

begin "CLAUDE.md: the next issue is opened before QA starts, so the factory works while QA tests"
next=$(grep -nF 'open the next issue before QA' "$PO/CLAUDE.md" | head -n 1 | cut -d: -f1)
qa=$(grep -nF "ask the \`qa\` subagent" "$PO/CLAUDE.md" | head -n 1 | cut -d: -f1)
[ -n "$next" ] && [ -n "$qa" ] && [ "$next" -lt "$qa" ] || fail "the next issue does not come before QA"
end

begin "START.md reads the vision, its done list, and starts the loop"
for text in 'CLAUDE.md' 'journal/VISION.md' 'Done means' 'journal/ROADMAP.md' 'journal/decisions/000-plan.md' 'po-journal-save'; do
  grep -qF -- "$text" "$PO/START.md" || fail "missing: $text"
done
end

begin "the qa skill names the app, the report file and its fields"
for text in 'http://loop-app:8080' 'journal/qa/<sha>-<n>.json' '"journeys"' '"findings"' '"evidence"' '"severity"'; do
  grep -qF -- "$text" "$SKILLS/qa/SKILL.md" || fail "missing: $text"
done
end

begin "no PO file names po-mcp, the eval gate or the experiment's product"
if grep -rIilE "po-mcp|experiment|(^|[^a-z_])evals?([^a-z_]|'s|\$)|gold set|statistik|stat\\.ee|openrouter|LLM_MODEL|estonian|eesti|valmis tähendab|küsimused" "$PO" "$ROOT/images/po"; then fail "a PO file still names one"; fi
grep -qF 'mcp__playwright__browser_navigate' "$AGENTS/qa.md" || fail "QA lost its browser"
grep -qF "user-facing language comes from \`VISION.md\`" "$PO/CLAUDE.md" || fail "the vision is not named as the source of the user-facing language"
end

begin "render.sh puts the stack's facts and the allowed hosts into CLAUDE.md and START.md"
RENDER=$CASE_DIR/po
mkdir -p "$RENDER"
cp "$PO/CLAUDE.md" "$PO/START.md" "$RENDER/"
OUTPUT=$(STACK=node-web EGRESS_HOSTS=a.example.com,b.example.org bash "$ROOT/images/po/render.sh" "$RENDER" "$ROOT/stacks" 2>&1)
STATUS=$?
expect_status 0
grep -qF "$(cat "$ROOT/stacks/node-web/po.md")" "$RENDER/CLAUDE.md" || fail "the stack's facts are not in CLAUDE.md"
grep -qF "outbound network reaches only \`a.example.com\` and \`b.example.org\`" "$RENDER/CLAUDE.md" || fail "the hosts are not in CLAUDE.md"
if grep -qE '@[A-Z_]+@' "$RENDER/CLAUDE.md" "$RENDER/START.md"; then fail "a placeholder is left"; fi
grep -qF '@STACK_FACTS@' "$PO/CLAUDE.md" || fail "the source CLAUDE.md has no @STACK_FACTS@"
grep -qF '@EGRESS_HOSTS@' "$PO/CLAUDE.md" || fail "the source CLAUDE.md has no @EGRESS_HOSTS@"
end

begin "render.sh puts the stack's facts in literally, & and backslashes included"
FAKE_STACKS=$CASE_DIR/stacks
mkdir -p "$FAKE_STACKS/node-web"
printf '%s\n' 'facts with & and \\ and more' > "$FAKE_STACKS/node-web/po.md"
cp "$PO/CLAUDE.md" "$PO/START.md" "$RENDER/"
OUTPUT=$(STACK=node-web EGRESS_HOSTS=a.example.com bash "$ROOT/images/po/render.sh" "$RENDER" "$FAKE_STACKS" 2>&1)
STATUS=$?
expect_status 0
grep -qF 'facts with & and \\ and more' "$RENDER/CLAUDE.md" || fail "the facts were changed"
grep -qF "text=\${text//@STACK_FACTS@/\"\$facts\"}" "$ROOT/images/po/render.sh" || fail "the replacement is not quoted (bash 5.2 turns & into the match)"
end

begin "render.sh says the app reaches no outside host when EGRESS_HOSTS is none"
cp "$PO/CLAUDE.md" "$PO/START.md" "$RENDER/"
OUTPUT=$(STACK=node-web EGRESS_HOSTS=none bash "$ROOT/images/po/render.sh" "$RENDER" "$ROOT/stacks" 2>&1)
STATUS=$?
expect_status 0
grep -qF 'outbound network reaches no host outside it' "$RENDER/CLAUDE.md" || fail "CLAUDE.md does not say no host"
if grep -qF "\`none\`" "$RENDER/CLAUDE.md"; then fail "none is shown as a host"; fi
end

begin "render.sh refuses a bad stack, bad hosts or an unknown placeholder"
for settings in "go a.example.com" "node-web a;b" "../x a.example.com"; do
  read -r stack hosts <<< "$settings"
  cp "$PO/CLAUDE.md" "$PO/START.md" "$RENDER/"
  OUTPUT=$(STACK=$stack EGRESS_HOSTS=$hosts bash "$ROOT/images/po/render.sh" "$RENDER" "$ROOT/stacks" 2>&1)
  STATUS=$?
  expect_status 2
done
cp "$PO/CLAUDE.md" "$PO/START.md" "$RENDER/"
printf '@SOMETHING_ELSE@\n' >> "$RENDER/START.md"
OUTPUT=$(STACK=node-web EGRESS_HOSTS=a.example.com bash "$ROOT/images/po/render.sh" "$RENDER" "$ROOT/stacks" 2>&1)
STATUS=$?
expect_status 1
expect_output_has "@SOMETHING_ELSE@"
end

begin "the po image renders the PO's files from STACK and EGRESS_HOSTS"
grep -qx 'ARG STACK' "$ROOT/images/po/Dockerfile" || fail "no ARG STACK"
grep -qx 'ARG EGRESS_HOSTS' "$ROOT/images/po/Dockerfile" || fail "no ARG EGRESS_HOSTS"
grep -qF 'render.sh /po /build/stacks' "$ROOT/images/po/Dockerfile" || fail "the image does not render /po"
end

begin "the devops skill names the logs and the status file"
for text in '/logs/deploy.log' '/logs/app.log' '/status/deployed.json'; do
  grep -qF -- "$text" "$SKILLS/devops/SKILL.md" || fail "missing: $text"
done
end

finish
