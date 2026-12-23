#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

SEED=$ROOT/setup/seed.sh
STACK_DIR=$ROOT/stacks/node-web
TICKET=$WORK/ticket.md
printf '# Ticket\n\nAsk something.\n' > "$TICKET"

mkdir -p "$WORK/curl-only"
ln -s "$HERE/stubs/curl" "$WORK/curl-only/curl"

SEED_CORE=$WORK/core
mkdir -p "$SEED_CORE"
cp -R "$CORE/factory" "$CORE/example" "$SEED_CORE/"
git init -q -b main "$SEED_CORE"
git -C "$SEED_CORE" add -A
git -C "$SEED_CORE" -c user.name=x -c user.email=x@x commit -q -m core
git -C "$SEED_CORE" tag v9.9.9

SEED_ENV=(FORGE_URL=https://forge.test APP_REPO=ownerone/app PO_TOKEN=tok-po STACK=node-web
  CORE_URL=https://core.test/ownerone/factory CORE_REF=v9.9.9)

setup_remotes() {
  REMOTE=$CASE_DIR/remote
  mkdir -p "$REMOTE/ownerone"
  git init -q --bare -b main "$REMOTE/ownerone/app.git"
  GIT_CONFIG_GLOBAL=$CASE_DIR/gitconfig
  printf '[url "file://%s/"]\n\tinsteadOf = https://forge.test/\n[url "file://%s"]\n\tinsteadOf = https://core.test/ownerone/factory\n' "$REMOTE" "$SEED_CORE" > "$GIT_CONFIG_GLOBAL"
  export GIT_CONFIG_GLOBAL
}

give_branch() {
  local work=$CASE_DIR/prefill
  rm -rf "$work"
  git init -q -b main "$work"
  git -C "$work" -c user.name=x -c user.email=x@x commit -q --allow-empty -m first
  git -C "$work" push -q "$REMOTE/ownerone/app.git" "main:$1"
}

seed_real() {
  OUTPUT=$(env "${SEED_ENV[@]}" "$@" PATH="$WORK/curl-only:$PATH" CORE="$SEED_CORE" bash "$SEED" "$TICKET" 2>&1)
  STATUS=$?
}

seed_fetching() {
  OUTPUT=$(env -u CORE "${SEED_ENV[@]}" "$@" PATH="$WORK/curl-only:$PATH" bash "$SEED" "$TICKET" 2>&1)
  STATUS=$?
}

seed_stub() {
  OUTPUT=$(env "${SEED_ENV[@]}" "$@" PATH="$HERE/stubs:$PATH" CORE="$SEED_CORE" bash "$SEED" "$TICKET" 2>&1)
  STATUS=$?
}

checkout() {
  local dir=$CASE_DIR/out-$1
  rm -rf "$dir"
  git clone -q --single-branch --branch "$1" "$REMOTE/ownerone/app.git" "$dir" 2> /dev/null
  printf '%s\n' "$dir"
}

echo "seed.sh"

begin "seeds main and the journal, and nothing else"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
JOURNAL_OUT=$(checkout journal)
[ -f "$APP/app/package.json" ] || fail "no app/package.json in the app repository"
[ -f "$APP/CLAUDE.md" ] || fail "no CLAUDE.md"
[ -f "$APP/.factory/config" ] || fail "no .factory/config"
[ -x "$APP/.factory/setup.sh" ] || fail ".factory/setup.sh is not executable"
[ -x "$APP/.factory/check.sh" ] || fail ".factory/check.sh is not executable"
[ -f "$APP/.forgejo/workflows/ci.yml" ] || fail "no ci.yml"
[ "$(git -C "$APP" log --format='%an <%ae>' | sort -u)" = "po <po@loop.invalid>" ] || fail "the app commit is not by po"
[ "$(git -C "$JOURNAL_OUT" log --format='%an <%ae>' | sort -u)" = "po <po@loop.invalid>" ] || fail "the journal commit is not by po"
[ "$(git -C "$APP" rev-list --count main)" = 1 ] || fail "not one commit"
[ "$(git -C "$REMOTE/ownerone/app.git" for-each-ref --format='%(refname:short)' | paste -sd ' ' -)" = "journal main" ] || fail "the branches differ"
expect_output_has "seeded ownerone/app: main and journal, core v9.9.9 from https://core.test/ownerone/factory"
end

begin "without CORE the core is fetched from CORE_URL"
setup_remotes
seed_fetching
expect_status 0
APP=$(checkout main)
[ -f "$APP/.forgejo/workflows/factory-spec.yml" ] || fail "no factory workflows from the fetched core"
end

begin "the seed's own core fetch carries no token"
setup_remotes
SPY=$WORK/git-spy
mkdir -p "$SPY"
REAL_GIT=$(type -P git)
cat > "$SPY/git" <<SCRIPT
#!/usr/bin/env bash
case " \$* " in
  *core.test*)
    line=core-git
    [ -z "\${PO_TOKEN:-}" ] || line="\$line PO_TOKEN"
    if env | grep -q '^GIT_CONFIG_VALUE_[0-9]*=.*Authorization'; then line="\$line config-header"; fi
    case " \$* " in *extraHeader* | *Authorization*) line="\$line arg-header" ;; esac
    printf '%s\n' "\$line" >> "$CASE_DIR/spy.log"
    ;;
esac
exec "$REAL_GIT" "\$@"
SCRIPT
chmod +x "$SPY/git"
OUTPUT=$(env -u CORE "${SEED_ENV[@]}" PATH="$SPY:$WORK/curl-only:$PATH" bash "$SEED" "$TICKET" 2>&1)
STATUS=$?
expect_status 0
[ -s "$CASE_DIR/spy.log" ] || fail "the core was not fetched through git"
if grep -v '^core-git$' "$CASE_DIR/spy.log"; then fail "a token went with the core fetch"; fi
end

begin "a core whose workflows cannot fetch from CORE_URL stops the seed before any write"
setup_remotes
OLD_CORE=$CASE_DIR/old-core
cp -R "$SEED_CORE" "$OLD_CORE"
sed -i.bak '/^ *CORE_URL:/d' "$OLD_CORE/example/.forgejo/workflows/factory-spec.yml"
rm -f "$OLD_CORE/example/.forgejo/workflows/factory-spec.yml.bak"
OUTPUT=$(env "${SEED_ENV[@]}" PATH="$WORK/curl-only:$PATH" CORE="$OLD_CORE" bash "$SEED" "$TICKET" 2>&1)
STATUS=$?
expect_status 2
expect_output_has "factory-spec.yml"
expect_output_has "v0.5.0"
[ -z "$(git -C "$REMOTE/ownerone/app.git" for-each-ref)" ] || fail "something was pushed"
end

begin "a CORE_URL the core is not at stops before any write"
setup_remotes
seed_fetching CORE_URL=https://nowhere.test/o/factory
expect_status 1
[ -z "$(git -C "$REMOTE/ownerone/app.git" for-each-ref)" ] || fail "something was pushed"
[ ! -s "$STUB_LOG" ] || fail "the forge was called"
end

begin "app/ is the stack's starting app, without node_modules or dist"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
expected=$(cd "$STACK_DIR/app" && find . -type f -not -path '*/node_modules/*' -not -path '*/dist/*' | sed 's|^\./||' | sort)
actual=$(cd "$APP/app" && git ls-files | sort)
[ "$expected" = "$actual" ] || fail "app/ differs: $(diff <(printf '%s\n' "$expected") <(printf '%s\n' "$actual") | tr '\n' ' ')"
end

begin "CLAUDE.md is the template's rules followed by the stack's"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
[ "$(cat "$APP/CLAUDE.md")" = "$(cat "$ROOT/template/CLAUDE.md"; echo; cat "$STACK_DIR/rules.md")" ] || fail "CLAUDE.md is not template + rules"
end

begin "each prompt is the template's followed by the stack's piece when there is one"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
for name in spec implement fix review rubric; do
  [ -s "$APP/.factory/prompts/$name.md" ] || { fail "no $name.md"; continue; }
  if [ -f "$STACK_DIR/factory/prompts/$name.md" ]; then
    expected=$(cat "$ROOT/template/.factory/prompts/$name.md"; echo; cat "$STACK_DIR/factory/prompts/$name.md")
  else
    expected=$(cat "$ROOT/template/.factory/prompts/$name.md")
  fi
  [ "$(cat "$APP/.factory/prompts/$name.md")" = "$expected" ] || fail "$name.md differs"
done
end

begin "the app repository holds nothing of the experiment's product"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
if grep -rIilE 'statistik|stat\.ee|openrouter|LLM_MODEL|estonian|eesti|eval:gate|app/eval|/mcp' "$APP" --exclude-dir=.git --exclude-dir=.forgejo; then fail "a product word is left"; fi
end

begin "the five workflows differ from the core's only in CORE_URL and CORE_REF"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
count=0
for file in "$CORE"/example/.forgejo/workflows/*.yml; do
  count=$((count + 1))
  name=$(basename "$file")
  seeded=$APP/.forgejo/workflows/$name
  [ -f "$seeded" ] || { fail "$name missing"; continue; }
  [ "$(wc -l < "$file")" = "$(wc -l < "$seeded")" ] || fail "$name: line count differs"
  removed=$(diff "$file" "$seeded" | grep '^<' | grep -vcE '^< +(CORE_URL: .*|CORE_REF: .*)$')
  added=$(diff "$file" "$seeded" | grep '^>' | grep -vcE '^> +(CORE_URL: https://core.test/ownerone/factory|CORE_REF: v9.9.9)$')
  [ "$removed" = 0 ] || fail "$name: a changed line is not one of the allowed"
  [ "$added" = 0 ] || fail "$name: a new line is not one of the allowed"
  grep -q '^  CORE_URL: https://core.test/ownerone/factory$' "$seeded" || fail "$name: CORE_URL not set"
  grep -q '^  CORE_REF: v9.9.9$' "$seeded" || fail "$name: CORE_REF not set"
done
[ "$count" = 5 ] || fail "the core has $count workflows, expected 5"
end

begin "VISION.md equals the ticket on both branches"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
JOURNAL_OUT=$(checkout journal)
cmp -s "$TICKET" "$APP/VISION.md" || fail "app VISION.md differs"
cmp -s "$TICKET" "$JOURNAL_OUT/VISION.md" || fail "journal VISION.md differs"
end

begin "the journal holds the roadmap and the two folders"
setup_remotes
seed_real
expect_status 0
JOURNAL_OUT=$(checkout journal)
[ -f "$JOURNAL_OUT/decisions/.gitkeep" ] || fail "no decisions/.gitkeep"
[ -f "$JOURNAL_OUT/qa/.gitkeep" ] || fail "no qa/.gitkeep"
[ "$(cat "$JOURNAL_OUT/ROADMAP.md")" = "$(printf '# Roadmap\n## Journeys\n## Features\n| Id | Title | Status | Issues |')" ] || fail "ROADMAP.md differs"
end

begin "the journal ignores the files Playwright writes by itself in qa/shots"
setup_remotes
seed_real
expect_status 0
JOURNAL_OUT=$(checkout journal)
[ "$(cat "$JOURNAL_OUT/.gitignore" 2> /dev/null)" = "$(printf 'qa/shots/*.yml\nqa/shots/.playwright-mcp/')" ] || fail ".gitignore differs"
mkdir -p "$JOURNAL_OUT/qa/shots/.playwright-mcp"
: > "$JOURNAL_OUT/qa/shots/page-2026-12-11T09-30-00.yml"
: > "$JOURNAL_OUT/qa/shots/.playwright-mcp/console.log"
: > "$JOURNAL_OUT/qa/shots/aaaa-1-J01.png"
OUTPUT=$(git -C "$JOURNAL_OUT" status --porcelain --untracked-files=all 2>&1)
expect_output "?? qa/shots/aaaa-1-J01.png"
end

begin "the labels are created, needs-owner among them"
setup_remotes
seed_real
expect_status 0
grep -q 'curl POST /repos/ownerone/app/labels .*"name":"approved"' "$STUB_LOG" || fail "no approved label on the app"
grep -q 'curl POST /repos/ownerone/app/labels .*"name":"queued"' "$STUB_LOG" || fail "no queued label on the app"
grep -q 'curl POST /repos/ownerone/app/labels .*"name":"needs-owner"' "$STUB_LOG" || fail "no needs-owner label"
end

begin "the token is in no file of the remotes or the work copies"
setup_remotes
seed_real
expect_status 0
if grep -rqF tok-po "$REMOTE"; then fail "the token is in a remote"; fi
if [[ $OUTPUT == *tok-po* ]]; then fail "the token is printed"; fi
end

begin "the token goes only through the environment, never an argument"
setup_remotes
seed_stub
expect_status 0
expect_no_log tok-po
grep -q 'user.name=po -c user.email=po@loop.invalid' "$STUB_LOG" || fail "not committed as po"
grep -q 'push -q --atomic https://forge.test/ownerone/app.git main journal$' "$STUB_LOG" || fail "no push of main and journal"
end

begin "a failing push shows git's reason with the token redacted"
setup_remotes
chmod -R a-w "$REMOTE/ownerone/app.git"
seed_real
chmod -R u+w "$REMOTE/ownerone/app.git"
expect_status 1
expect_output_has "pushing ownerone/app failed"
expect_output_has "remote unpack failed"
if [[ $OUTPUT == *tok-po* ]]; then fail "the token is printed"; fi
end

begin "the usage line says a partial seed is repaired by hand"
setup_remotes
OUTPUT=$(env "${SEED_ENV[@]}" PATH="$WORK/curl-only:$PATH" CORE="$SEED_CORE" bash "$SEED" 2>&1)
expect_output_has "repaired by hand"
end

for branch in main journal; do
  begin "a repository that has the branch $branch is refused before any write"
  setup_remotes
  give_branch "$branch"
  seed_real
  expect_status 3
  expect_output_has "already has a branch"
  [ "$(git -C "$REMOTE/ownerone/app.git" for-each-ref --format='%(refname:short)')" = "$branch" ] || fail "something was pushed"
  [ ! -s "$STUB_LOG" ] || fail "the forge was called"
  end
done

begin "stubbed git: an existing branch stops at ls-remote"
setup_remotes
seed_stub STUB_GIT_LS_REMOTE="abc refs/heads/main"
expect_status 3
expect_no_log " push "
expect_no_log " commit "
end

begin "a CORE_REF that is neither a tag nor a full commit is refused"
setup_remotes
for ref in main 0123456789abcdef v1.2; do
  seed_real CORE_REF=$ref
  expect_status 2
  expect_output_has "CORE_REF must be"
done
[ ! -s "$STUB_LOG" ] || fail "the forge was called"
end

begin "a stack the loop has no folder for is refused before any write"
setup_remotes
for stack in go ../template ""; do
  seed_real STACK=$stack
  expect_status 2
  expect_output_has STACK
done
[ -z "$(git -C "$REMOTE/ownerone/app.git" for-each-ref)" ] || fail "something was pushed"
[ ! -s "$STUB_LOG" ] || fail "the forge was called"
end

begin "a missing variable or a bad ticket is refused"
setup_remotes
seed_real CORE_REF=
expect_status 2
seed_real APP_REPO=nonsense
expect_status 2
seed_real CORE_URL=http://core.test/o/factory
expect_status 2
OUTPUT=$(env "${SEED_ENV[@]}" PATH="$WORK/curl-only:$PATH" CORE="$SEED_CORE" bash "$SEED" "$WORK/missing.md" 2>&1)
STATUS=$?
expect_status 2
end

begin "a forge error on the labels is an error"
setup_remotes
STUB_API_FAIL_ON="POST /repos/ownerone/app/labels" seed_real
expect_status 1
end

echo "the node-web stack"

begin "ci.yml is called CI, has one job checks on agent, and holds no secret"
ci=$STACK_DIR/ci.yml
grep -q '^name: CI$' "$ci" || fail "name is not CI"
[ "$(sed -n '/^jobs:$/,$p' "$ci" | grep -c '^  [a-z_-]*:$')" = 1 ] || fail "not exactly the job checks"
grep -q '^  checks:$' "$ci" || fail "no checks job"
grep -q '^    runs-on: agent$' "$ci" || fail "checks is not on agent"
if grep -qE 'secrets\.|FACTORY_TOKEN|CLAUDE_CODE_OAUTH_TOKEN' "$ci"; then fail "ci.yml reads a secret"; fi
for step in "npm ci" "npm run typecheck" "npm run lint" "npm test" "npm run build"; do
  grep -q "run: $step\$" "$ci" || fail "no step: $step"
done
end

begin ".factory/config is valid for the core and names the stack"
setup_remotes
seed_real
expect_status 0
APP=$(checkout main)
OUTPUT=$(FACTORY_CONFIG=$APP/.factory/config bash -c '. "$1/factory/config.sh"; factory_config_check && factory_config writable_paths && factory_config stacks && factory_model_override' x "$CORE" 2>&1)
STATUS=$?
expect_status 0
expect_output "$(printf 'app/\nnode-web@app\nclaude-sonnet-5-5')"
end

begin "every rule id the rubric names is one of the core's"
schema=$CORE/factory/review/findings-schema.json
rubric=$ROOT/template/.factory/prompts/rubric.md
known=$(jq -r '.properties.findings.items.properties.rule.enum[]' "$schema" | sort)
named=$(grep -oE '^\| .[a-z-]+. \|' "$rubric" | tr -d '|` ' | sort -u)
[ -n "$named" ] || fail "the rubric names no rule"
for id in $named; do
  grep -qxF "$id" <<< "$known" || fail "rule id $id is not in the core's schema"
done
end

begin ".factory/check.sh lists typecheck, runs it in app/ and fails on a type error"
chk=$STACK_DIR/factory/check.sh
[ -x "$chk" ] || fail "check.sh is not executable"
OUTPUT=$(bash "$chk" --list 2>&1)
STATUS=$?
expect_status 0
expect_output typecheck
OUTPUT=$(bash "$chk" nonsense 2>&1)
STATUS=$?
expect_status 2
FIX=$CASE_DIR/proj
mkdir -p "$FIX/.factory" "$FIX/app" "$FIX/bin"
cp "$chk" "$FIX/.factory/check.sh"
cat > "$FIX/bin/npm" <<STUB
#!/bin/sh
echo "error TS1: boom"
exit \${NPM_EXIT:-0}
STUB
chmod +x "$FIX/bin/npm"
OUTPUT=$(PATH="$FIX/bin:$PATH" bash "$FIX/.factory/check.sh" typecheck 2>&1)
STATUS=$?
expect_status 0
expect_output "ok typecheck"
OUTPUT=$(NPM_EXIT=1 PATH="$FIX/bin:$PATH" bash "$FIX/.factory/check.sh" typecheck 2>&1)
STATUS=$?
expect_status 1
expect_output_has "FAIL typecheck"
expect_output_has "error TS1: boom"
end

begin "the implement and fix prompts tell the agents to use factory-check typecheck"
for name in implement fix; do
  grep -q 'factory-check typecheck' "$STACK_DIR/factory/prompts/$name.md" || fail "$name.md lacks factory-check typecheck"
  if grep -q 'npm run typecheck' "$STACK_DIR/factory/prompts/$name.md"; then fail "$name.md names npm run typecheck"; fi
done
end

begin "package.json has the scripts the node-web check and the CI run"
for script in dev build start typecheck lint test; do
  jq -e --arg s "$script" '.scripts[$s] | type == "string"' "$STACK_DIR/app/package.json" > /dev/null || fail "no script $script"
done
[ "$(jq -r .name "$STACK_DIR/app/package.json")" = app ] || fail "the package is not called app"
end

begin "setup.sh installs in app/ and the Dockerfile runs as a non-root user on Node 24"
grep -q 'cd app && npm ci' "$STACK_DIR/factory/setup.sh" || fail "setup.sh does not npm ci in app"
grep -q '^FROM node:24' "$STACK_DIR/app/Dockerfile" || fail "not Node 24"
grep -q '^USER node$' "$STACK_DIR/app/Dockerfile" || fail "no non-root user"
grep -q '"node", "server/index.ts"' "$STACK_DIR/app/Dockerfile" || fail "does not run node server/index.ts"
end

begin "node_modules and dist are kept out of git"
grep -qx 'node_modules/' "$STACK_DIR/app/.gitignore" || fail "node_modules not ignored"
grep -qx 'dist/' "$STACK_DIR/app/.gitignore" || fail "dist not ignored"
end

begin "the template keeps the loop's rules for every stack"
for text in 'port 8080' '/health' '/data' 'proxy' '"level":"error"' 'VISION.md' 'No comments in code'; do
  grep -qF -- "$text" "$ROOT/template/CLAUDE.md" || fail "CLAUDE.md lacks: $text"
done
end

finish
