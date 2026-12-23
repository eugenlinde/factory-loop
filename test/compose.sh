#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

ENV_KEYS="FORGE_URL APP_REPO PO_TOKEN CLAUDE_CODE_OAUTH_TOKEN CORE_URL CORE_REF STACK EGRESS_HOSTS"

env_value() {
  sed -n "s/^$1=//p" "$2" | head -n 1
}

has_key() {
  grep -qE "^$1=." "$2"
}

echo "compose.sh"

begin "the example env files name every key"
for key in $ENV_KEYS; do
  has_key "$key" "$ROOT/.env.example" 2> /dev/null || fail ".env.example lacks $key"
done
[ -f "$ROOT/app-config/app.env.example" ] && [ ! -s "$ROOT/app-config/app.env.example" ] || fail "app-config/app.env.example is not an empty file"
[ "$(grep -c = "$ROOT/.env.example")" = 8 ] || fail ".env.example asks for more than the eight values"
[ "$(env_value CORE_URL "$ROOT/.env.example")" = https://github.com/eugenlinde/factory ] || fail "the core does not come from the public repository by default"
[ "$(env_value STACK "$ROOT/.env.example")" = node-web ] || fail "the example stack is not node-web"
end

begin "the egress proxy denies by default and allows only the hosts in EGRESS_HOSTS"
grep -qx 'FilterDefaultDeny Yes' "$ROOT/egress/tinyproxy.conf" 2> /dev/null || fail "no FilterDefaultDeny Yes"
grep -qx 'Filter "/etc/tinyproxy/filter"' "$ROOT/egress/tinyproxy.conf" 2> /dev/null || fail "no filter file"
grep -qx 'FilterURLs Off' "$ROOT/egress/tinyproxy.conf" 2> /dev/null || fail "filters URLs, not hosts"
grep -qx 'ConnectPort 443' "$ROOT/egress/tinyproxy.conf" 2> /dev/null || fail "CONNECT not limited to 443"
[ ! -e "$ROOT/egress/filter" ] || fail "a fixed filter file is still in the repository"
grep -qx 'ARG EGRESS_HOSTS' "$ROOT/egress/Dockerfile" 2> /dev/null || fail "the egress image takes no EGRESS_HOSTS"
grep -qF "filter.sh \"\$EGRESS_HOSTS\" > /etc/tinyproxy/filter" "$ROOT/egress/Dockerfile" 2> /dev/null || fail "the filter is not built from EGRESS_HOSTS"
end

begin "the filter has one anchored line per host"
OUTPUT=$(bash "$ROOT/egress/filter.sh" "a.example.com,b-c.example.org" 2>&1)
STATUS=$?
expect_status 0
[ "$OUTPUT" = "$(printf '%s\n' '^a\.example\.com$' '^b-c\.example\.org$')" ] || fail "the filter differs: $OUTPUT"
end

begin "EGRESS_HOSTS=none builds an empty filter, which the proxy's default deny turns into no host at all"
OUTPUT=$(bash "$ROOT/egress/filter.sh" none 2>&1)
STATUS=$?
expect_status 0
expect_output ""
grep -qx 'FilterDefaultDeny Yes' "$ROOT/egress/tinyproxy.conf" || fail "the proxy does not deny by default"
end

begin "a malformed host list builds no filter"
for value in 'a.b;rm' '*.x.com' 'https://x.com' 'x.com,,y.com' 'x.com, y.com' 'localhost' '' 'x.com,'; do
  stdout=$(bash "$ROOT/egress/filter.sh" "$value" 2> /dev/null)
  status=$?
  [ "$status" -eq 2 ] || fail "'$value' exited $status"
  [ -z "$stdout" ] || fail "'$value' printed a filter"
done
end

begin "the build context leaves out the local private patterns and env files"
for name in .private-patterns .env; do
  grep -qxF "$name" "$ROOT/.dockerignore" || fail ".dockerignore lacks $name"
done
end

begin "no local runner: the factory's jobs run on the forge's own runners"
for path in runner images/job test/stubs/forgejo-runner; do
  [ ! -e "$ROOT/$path" ] || fail "$path is still there"
done
for file in .env.example compose.yml README.md bin/lib.sh; do
  if grep -qE 'RUNNER_TOKEN|JOB_IMAGE|loop-(agent|host|job)' "$ROOT/$file"; then fail "$file still names the local runner"; fi
done
end

po_entry() {
  mkdir -p "$CASE_DIR/po" "$CASE_DIR/journal" "$CASE_DIR/state"
  cat > "$CASE_DIR/po/run.sh" <<'SCRIPT'
#!/usr/bin/env bash
echo "run.sh ran in $PWD with $JOURNAL"
SCRIPT
  chmod +x "$CASE_DIR/po/run.sh"
  OUTPUT=$(env -i PATH="$HERE/stubs:$PATH" STUB_LOG="$STUB_LOG" LOOP_BIN="$ROOT/bin" \
    PO_DIR="$CASE_DIR/po" JOURNAL="$CASE_DIR/journal" STATE="$CASE_DIR/state" FORGE_URL=https://forge.test \
    APP_REPO=owner/app PO_TOKEN=po-secret-456 CLAUDE_CODE_OAUTH_TOKEN=oauth-secret-789 "$@" \
    bash "$ROOT/images/po/entrypoint.sh" 2>&1)
  STATUS=$?
}

begin "the po entrypoint clones the journal when it is missing, then runs the loop"
po_entry
expect_status 0
expect_log_exactly "git clone -q --single-branch --branch journal https://forge.test/owner/app.git $CASE_DIR/journal"
expect_output_has "run.sh ran in"
expect_output_has "with $CASE_DIR/journal"
[ "$(cat "$CASE_DIR/state/app-repo" 2> /dev/null)" = "https://forge.test/owner/app" ] || fail "the state does not record which repository it belongs to"
end

begin "the po entrypoint keeps an existing journal of the same repository"
mkdir -p "$CASE_DIR/journal/.git" "$CASE_DIR/state"
printf '%s\n' https://forge.test/owner/app > "$CASE_DIR/state/app-repo"
po_entry
expect_status 0
expect_no_log "git"
expect_output_has "run.sh ran in"
end

begin "the po entrypoint refuses the volumes of another loop"
mkdir -p "$CASE_DIR/journal/.git" "$CASE_DIR/state"
printf '%s\n' https://forge.test/someone/other > "$CASE_DIR/state/app-repo"
po_entry
expect_status 2
expect_output_has "https://forge.test/someone/other"
expect_output_has "docker compose down -v"
expect_no_log "git"
if grep -qF "run.sh ran" <<< "$OUTPUT"; then fail "the loop ran on another loop's state"; fi
end

begin "the po entrypoint refuses state that does not say whose it is"
for leftover in journal/.git state/session-id state/started-at; do
  rm -rf "$CASE_DIR/journal" "$CASE_DIR/state"
  mkdir -p "$CASE_DIR/journal" "$CASE_DIR/state"
  if [ "$leftover" = journal/.git ]; then mkdir -p "$CASE_DIR/$leftover"; else echo 1 > "$CASE_DIR/$leftover"; fi
  po_entry
  expect_status 2
  if grep -qF "run.sh ran" <<< "$OUTPUT"; then fail "the loop ran on unknown state ($leftover)"; fi
done
end

begin "the po entrypoint stops when the journal cannot be cloned"
po_entry STUB_GIT_FAIL_ON=clone
expect_status 1
expect_output_has "cloning the branch journal of owner/app failed"
if grep -qF "run.sh ran" <<< "$OUTPUT"; then fail "the loop ran without a journal"; fi
end

begin "as po, the entrypoint and run.sh read the Claude token from its secret file, and run.sh gives it only to claude"
for script in "$ROOT/images/po/entrypoint.sh" "$ROOT/po/run.sh"; do
  grep -qx "loop_claude_token || exit 2" "$script" || fail "$(basename "$script") does not read the token file as po"
  if grep -q 'export CLAUDE_CODE_OAUTH_TOKEN' "$script"; then fail "$(basename "$script") exports the token"; fi
done
grep -qF "CLAUDE_CODE_OAUTH_TOKEN=\"\${CLAUDE_CODE_OAUTH_TOKEN-}\" timeout \"\$left\" claude " "$ROOT/po/run.sh" || fail "run.sh does not hand the token to the claude call"
end

begin "the po entrypoint refuses a missing Claude token"
po_entry CLAUDE_CODE_OAUTH_TOKEN=
expect_status 2
expect_no_log "git"
end

begin "the po image runs as a non-root user and its /po is not the user's"
last_user=$(grep -E '^USER ' "$ROOT/images/po/Dockerfile" 2> /dev/null | tail -n 1)
[ "$last_user" = "USER po" ] || fail "the last USER is '$last_user'"
grep -qE 'chown po:po /po/journal' "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "/po/journal is not the po user's"
end

begin "the po image keeps the FORGE_URL it was built with in a root-owned /etc/loop/forge-url"
dockerfile=$ROOT/images/po/Dockerfile
write_line=$(grep -n "> /etc/loop/forge-url" "$dockerfile" 2> /dev/null | cut -d: -f1)
user_line=$(grep -n '^USER po$' "$dockerfile" 2> /dev/null | cut -d: -f1)
if [ -z "$write_line" ] || [ -z "$user_line" ] || [ "$write_line" -gt "$user_line" ]; then fail "/etc/loop/forge-url is not written as root"; fi
grep -qF 'chmod 644 /etc/loop/forge-url' "$dockerfile" || fail "/etc/loop/forge-url is not read-only for others"
if grep -E 'chown' "$dockerfile" | grep -q '/etc/loop'; then fail "/etc/loop is handed to another user"; fi
if grep -E 'chmod' "$dockerfile" | grep '/etc/loop' | grep -qvE 'chmod 644 /etc/loop/[a-z-]+( /etc/loop/[a-z-]+)*( |$)'; then fail "/etc/loop is made writable"; fi
script=$(sed -n "s|^  && FORGE_URL=\"\$FORGE_URL\" bash -c '\(.*\)' > /etc/loop/forge-url \\\\\$|\1|p" "$dockerfile")
[ -n "$script" ] || fail "no script writes /etc/loop/forge-url"
script=${script//\/build\/bin\/lib.sh/$ROOT/bin/lib.sh}
OUTPUT=$(env -i PATH="$PATH" FORGE_URL=https://forge.test/ bash -c "$script" 2>&1)
STATUS=$?
expect_status 0
expect_output "https://forge.test"
OUTPUT=$(env -i PATH="$PATH" FORGE_URL='javascript:alert(1)' bash -c "$script" 2>&1)
STATUS=$?
expect_status 2
grep -qF "after changing \`FORGE_URL\` in \`.env\`, build again" "$ROOT/README.md" || fail "the README does not say to build again after a FORGE_URL change"
end

begin "both images clone the core from CORE_URL at a CORE_REF with no default, and need no token for it"
for image in po deployer; do
  grep -qx 'ARG CORE_REF' "$ROOT/images/$image/Dockerfile" 2> /dev/null || fail "$image: CORE_REF has a default or is missing"
  grep -qx 'ARG CORE_URL' "$ROOT/images/$image/Dockerfile" 2> /dev/null || fail "$image: CORE_URL has a default or is missing"
  ! grep -qE 'CORE_REPO|mount=type=secret' "$ROOT/images/$image/Dockerfile" 2> /dev/null || fail "$image: still uses CORE_REPO or a build secret"
done
end

begin "the po image installs the pinned MCP packages from the version files"
grep -qF 'po/PLAYWRIGHT_MCP_VERSION' "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "PLAYWRIGHT_MCP_VERSION not read"
! grep -qF 'INSPECTOR_VERSION' "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "INSPECTOR_VERSION is still read"
end

begin "the po image installs the Claude Code version in images/CLAUDE_CODE_VERSION"
version=$(cat "$ROOT/images/CLAUDE_CODE_VERSION" 2> /dev/null)
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "images/CLAUDE_CODE_VERSION is not one version: '$version'"
grep -qx 'COPY images/CLAUDE_CODE_VERSION /tmp/versions/' "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "po: the version file is not read"
grep -qF "\"@anthropic-ai/claude-code@\$claude_code\"" "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "po: claude-code is not installed at the file's version"
if grep -qE 'claude-code@[0-9]' "$ROOT/images/po/Dockerfile" 2> /dev/null; then fail "po: a second pin"; fi
! grep -qF 'PLAYWRIGHT_MCP_BROWSER' "$ROOT/images/po/Dockerfile" 2> /dev/null || fail "the browser is chosen by the environment, not by .mcp.json"
end

CORE_SHA=cccccccccccccccccccccccccccccccccccccccc

fetch_core() {
  printf 'forge-secret-321\n' > "$CASE_DIR/token"
  OUTPUT=$(env -i PATH="$HERE/stubs:$PATH" STUB_LOG="$STUB_LOG" CORE_URL=https://github.example/owner/factory \
    CORE_REF="$CORE_SHA" FORGE_TOKEN_FILE="$CASE_DIR/token" PO_TOKEN=forge-secret-321 "$@" bash "$ROOT/images/fetch-core.sh" "$CASE_DIR/core" 2>&1)
  STATUS=$?
}

begin "an image build fetches the core from CORE_URL at CORE_REF and sends no token"
mkdir -p "$CASE_DIR/core/factory"
: > "$CASE_DIR/core/factory/forge.sh"
fetch_core
expect_status 0
expect_log_exactly \
  "git init -q $CASE_DIR/core" \
  "git -C $CASE_DIR/core fetch -q --depth 1 https://github.example/owner/factory $CORE_SHA" \
  "git -C $CASE_DIR/core checkout -q FETCH_HEAD"
if grep -qiE 'forge-secret-321|extraHeader|Authorization' "$STUB_LOG" || grep -qF forge-secret-321 <<< "$OUTPUT"; then fail "a token went with the fetch"; fi
expect_output_has "fetched https://github.example/owner/factory at $CORE_SHA"
end

begin "an image build refuses a CORE_URL that is not https"
fetch_core CORE_URL=http://github.example/owner/factory
expect_status 2
expect_output_has CORE_URL
expect_no_log "git"
end

begin "an image build refuses a CORE_REF that is not a tag or a commit"
fetch_core CORE_REF=main
expect_status 2
expect_output_has "CORE_REF must be a tag vX.Y.Z or a 40-character commit"
expect_no_log "git"
fetch_core CORE_REF=
expect_status 2
end

begin "an image build refuses a repository that is not the core"
fetch_core
expect_status 1
expect_output_has "is not the factory's core"
end

begin "every code fence in the README is closed by a fence on its own line"
OUTPUT=$(awk '
  /^ *```/ {
    if (!fenced) { fenced = 1; opened = NR; next }
    if ($0 ~ /^ *```$/) { fenced = 0; next }
    print "line " NR ": text after a closing fence"
    fenced = 0
  }
  END { if (fenced) print "line " opened ": a fence that is never closed" }' "$ROOT/README.md" 2>&1)
expect_output ""
end

begin "the README lists the dry-run checks"
for text in '## Dry-run checks' 'mcp__playwright__browser_run_code_unsafe' 'stays in the foreground' 'X=y po-approve' \
  '/dev/fd/../environ' 'fetch by commit' 'skills:' "QA's screenshots land" 'forge_token' 'Actions are enabled'; do
  grep -qF -- "$text" "$ROOT/README.md" || fail "README lacks: $text"
done
end

begin "the README's commands after the loop use paths the po image has"
for command in 'docker compose run --rm --no-deps --entrypoint /opt/loop/report/report.sh po' \
  'docker compose run --rm --no-deps --entrypoint /opt/loop/bin/po-journal-save po "Report"'; do
  grep -qxF -- "$command" "$ROOT/README.md" || fail "README lacks: $command"
done
grep -qx 'COPY report /opt/loop/report' "$ROOT/images/po/Dockerfile" || fail "the image has no /opt/loop/report"
grep -qx 'COPY bin /opt/loop/bin' "$ROOT/images/po/Dockerfile" || fail "the image has no /opt/loop/bin"
[ -x "$ROOT/report/report.sh" ] && [ -x "$ROOT/bin/po-journal-save" ] || fail "a script is not executable"
end

if ! command -v docker > /dev/null 2>&1 || ! docker compose version > /dev/null 2>&1; then
  echo "  skip: Docker with the compose plugin is not installed; compose.yml not checked"
  finish
  exit
fi

mkdir -p "$WORK/loop"
COPY=$(cd "$WORK/loop" && pwd -P)
for item in compose.yml images egress app-config; do
  [ ! -e "$ROOT/$item" ] || cp -R "$ROOT/$item" "$COPY/"
done
cp "$ROOT/.env.example" "$COPY/.env" 2> /dev/null
cp "$ROOT/app-config/app.env.example" "$COPY/app-config/app.env" 2> /dev/null

compose_config() {
  (cd "$COPY" && env -i PATH="$PATH" HOME="$HOME" docker compose config --format json 2>&1)
}

CONFIG=$(compose_config)
CONFIG_STATUS=$?

service_query() {
  jq -e "$1" <<< "$CONFIG" > /dev/null 2>&1
}

begin "docker compose config accepts the example env files"
OUTPUT=$CONFIG
STATUS=$CONFIG_STATUS
expect_status 0
service_query '.services | keys == ["deployer", "egress", "gateway", "logwatch", "po"]' || fail "the services differ"
end

begin "the egress image is built with EGRESS_HOSTS from .env"
OUTPUT=$CONFIG
hosts=$(env_value EGRESS_HOSTS "$ROOT/.env.example")
jq -e --arg hosts "$hosts" '.services.egress.build.args.EGRESS_HOSTS == $hosts' <<< "$CONFIG" > /dev/null 2>&1 || fail "egress does not get EGRESS_HOSTS"
end

begin "the po image is built with STACK and EGRESS_HOSTS from .env"
OUTPUT=$CONFIG
jq -e --arg stack "$(env_value STACK "$ROOT/.env.example")" --arg hosts "$(env_value EGRESS_HOSTS "$ROOT/.env.example")" \
  '.services.po.build.args.STACK == $stack and .services.po.build.args.EGRESS_HOSTS == $hosts' <<< "$CONFIG" > /dev/null 2>&1 || fail "po does not get STACK and EGRESS_HOSTS"
end

begin "only the deployer mounts the Docker socket"
OUTPUT=$CONFIG
service_query '[.services | to_entries[] | select(any(.value.volumes[]?; .source == "/var/run/docker.sock")) | .key] | sort == ["deployer"]' ||
  fail "the socket holders differ"
end

begin "po does not see the app's own secrets"
OUTPUT=$CONFIG
service_query '.services.po | has("env_file") | not' || fail "po reads an env file"
service_query '[.services.po.volumes[] | .source // ""] | any(test("app-config")) | not' || fail "po mounts app-config"
end

begin "po gets the forge and Claude tokens only as secret files, never in its environment"
OUTPUT=$CONFIG
service_query '[.services.po.secrets[].source] | sort == ["claude_token", "forge_token"]' || fail "po's secrets differ"
service_query '.secrets.claude_token.environment == "CLAUDE_CODE_OAUTH_TOKEN"' || fail "claude_token does not come from CLAUDE_CODE_OAUTH_TOKEN"
service_query '.secrets.forge_token.environment == "PO_TOKEN"' || fail "forge_token does not come from PO_TOKEN"
service_query '.services.po.environment | has("PO_TOKEN") or has("CLAUDE_CODE_OAUTH_TOKEN") | not' || fail "a token is in po's environment"
end

begin "the journal lives in APP_REPO, the core comes from CORE_URL, and one token serves the forge"
OUTPUT=$CONFIG
token=$(env_value PO_TOKEN "$ROOT/.env.example")
url=$(env_value CORE_URL "$ROOT/.env.example")
jq -e --arg url "$url" '[.services[].build.args // {} | .CORE_URL // empty] | length > 0 and all(. == $url)' <<< "$CONFIG" > /dev/null 2>&1 || fail "the core does not come from CORE_URL"
jq -e '[.services[].build.args // {} | has("CORE_REPO")] | any | not' <<< "$CONFIG" > /dev/null 2>&1 || fail "a build still gets CORE_REPO"
jq -e '[.services[].build.secrets // [] | length] | add == 0' <<< "$CONFIG" > /dev/null 2>&1 || fail "a build still gets a secret"
jq -e --arg token "$token" '.services.deployer.environment.DEPLOY_TOKEN == $token' <<< "$CONFIG" > /dev/null 2>&1 || fail "the deployer does not use PO_TOKEN"
if grep -rnE '\bJOURNAL_REPO\b|\bOWNER\b' "$ROOT/bin" "$ROOT/images" "$ROOT/setup" "$ROOT/report" "$ROOT/compose.yml" "$ROOT/.env.example" "$ROOT/README.md" > /dev/null; then fail "a separate owner or journal repository is still named"; fi
end

begin "po's repository is a build argument the image keeps in a root-owned file, and po gets no environment from compose"
OUTPUT=$CONFIG
service_query '.services.po | has("environment") | not' || fail "po still gets an environment from compose"
service_query '.services.po.build.args | [.APP_REPO, .FORGE_URL] | all(. != null and . != "")' || fail "po's build lacks the repository or the forge argument"
grep -qx "ARG APP_REPO" "$ROOT/images/po/Dockerfile" || fail "the po image takes no APP_REPO argument"
grep -qF "chmod 644 /etc/loop/app-repo" "$ROOT/images/po/Dockerfile" || fail "the file is not root's and read-only for others"
script=$(sed -n "s|^RUN APP_REPO=\"\$APP_REPO\" bash -c '\(.*\)' \\\\\$|\1|p" "$ROOT/images/po/Dockerfile")
[ -n "$script" ] || fail "no script writes the repository file"
script=${script//\/opt\/loop\/bin\/lib.sh/$ROOT/bin/lib.sh}
script=${script//\/etc\/loop\//$CASE_DIR/}
OUTPUT=$(env -i PATH="$PATH" APP_REPO=owner/app bash -c "$script" 2>&1 && cat "$CASE_DIR/app-repo")
STATUS=$?
expect_status 0
expect_output "owner/app"
for bad in APP_REPO=app APP_REPO= "APP_REPO=\$(id)/x"; do
  rm -f "$CASE_DIR/app-repo"
  OUTPUT=$(env -i PATH="$PATH" "$bad" bash -c "$script" 2>&1)
  STATUS=$?
  expect_status 2
  [ ! -e "$CASE_DIR/app-repo" ] || fail "an invalid $bad is written"
done
end

begin "po's blocking tools return after 480 seconds, before Bash's 600-second timeout"
OUTPUT=$CONFIG
grep -qx "    LOOP_WAIT_LIMIT=480" "$ROOT/bin/lib.sh" || fail "the po user's clean environment does not set LOOP_WAIT_LIMIT to 480"
for tool in po-wait po-deployed; do
  grep -qF "limit=\${LOOP_WAIT_LIMIT:-540}" "$ROOT/bin/$tool" || fail "$tool does not read LOOP_WAIT_LIMIT"
done
end

begin "every service gets only its own keys"
OUTPUT=$CONFIG
service_query '.services.deployer.environment | keys == ["APP_REPO", "DEPLOY_TOKEN", "FORGE_URL", "LOGS", "LOOP_DIR", "SRC_DIR", "STATUS"]' || fail "deployer's keys differ"
service_query '.services.logwatch.environment | keys == ["APP_REPO", "CORE", "FORGE_URL", "LOGS", "PO_TOKEN", "STATE"]' || fail "logwatch's keys differ"
service_query '[.services[] | select(has("env_file"))] | length == 0' || fail "a service reads an env file"
service_query '[.services.egress, .services.gateway | .environment // {} | length] == [0, 0]' || fail "egress or gateway get keys"
end

begin "only the gateway publishes a port, on 127.0.0.1 only"
OUTPUT=$CONFIG
service_query '[.services | to_entries[] | select((.value.ports // []) | length > 0) | .key] == ["gateway"]' || fail "another service publishes a port"
service_query '.services.gateway.ports | length > 0 and all(.host_ip == "127.0.0.1")' || fail "the gateway binds beyond 127.0.0.1"
service_query '.services.gateway.ports == [{"mode": "ingress", "host_ip": "127.0.0.1", "target": 8080, "published": "8080", "protocol": "tcp"}]' ||
  fail "the gateway does not publish 127.0.0.1:8080"
end

begin "loop-internal is internal and has a fixed name"
OUTPUT=$CONFIG
service_query '.networks["loop-internal"] | .internal == true and .name == "loop-internal"' || fail "loop-internal is not internal"
service_query '[.services | to_entries[] | select(.value.networks | has("loop-internal")) | .key] | sort == ["deployer", "egress", "gateway", "po"]' ||
  fail "the services on loop-internal differ"
service_query '.services.logwatch.networks | keys == ["default"]' || fail "logwatch is not on default only"
end

begin "po mounts /logs and /status read-only and writes only its own volumes"
OUTPUT=$CONFIG
service_query '.services.po.volumes | any(.target == "/logs" and .source == "logs" and .read_only == true)' || fail "/logs is not read-only"
service_query '.services.po.volumes | any(.target == "/status" and .source == "status" and .read_only == true)' || fail "/status is not read-only"
service_query '[.services.po.volumes[] | select(.read_only != true) | .target] | sort == ["/home/po/.claude", "/po-logs", "/po/journal", "/state"]' ||
  fail "po writes elsewhere"
service_query '.services.po.volumes | all(.type == "volume")' || fail "po bind-mounts the host"
service_query '.services.po.volumes | any(.target == "/home/po/.claude" and .source == "po-home")' || fail "po-home is not mounted at /home/po/.claude"
end

begin "QA opens the app as loop-app: browsers force https on every host under .app, the host app included"
grep -A2 '^      loop-internal:$' "$ROOT/app-config/compose.app.yml" | grep -qx '          - loop-app' || fail "the app has no alias loop-app"
if grep -rnF 'http://app:' "$ROOT/po" "$ROOT/bin" "$ROOT/deployer" > /dev/null; then fail "a file still opens the host app"; fi
end

begin "the deployer sees only app-config, read-only, and never .env"
OUTPUT=$CONFIG
jq -e --arg dir "$COPY/app-config" '.services.deployer.volumes | any(.type == "bind" and .source == $dir and .target == "/loop" and .read_only == true)' <<< "$CONFIG" > /dev/null 2>&1 ||
  fail "/loop is not app-config, read-only"
jq -e --arg dir "$COPY/app-config" '[.services.deployer.volumes[] | select(.type == "bind") | .source] | sort == (["/var/run/docker.sock", $dir] | sort)' <<< "$CONFIG" > /dev/null 2>&1 ||
  fail "the deployer binds more of the host"
[ "$(git -C "$ROOT" ls-files app-config)" = "$(printf '%s\n' app-config/app.env.example app-config/compose.app.yml)" ] || fail "app-config holds more than the app's compose file and env example"
service_query '[.services.deployer.volumes[] | .target] | index("/state") == null' || fail "the deployer mounts the state volume"
end

begin "the long-running scripts run under an init process"
OUTPUT=$CONFIG
service_query '[.services.po, .services.deployer, .services.logwatch | .init] == [true, true, true]' || fail "po, deployer or logwatch has no init"
end

begin "the README says how to stop the builds that go on on the server"
section=$(awk '/^## STOP$/ { on = 1; next } /^## / { on = 0 } on' "$ROOT/README.md")
for text in 'docker compose stop' 'FACTORY_ENABLED' 'Actions'; do
  grep -qF "$text" <<< "$section" || fail "STOP does not name: $text"
done
end

begin "po does not restart by itself; every other service does"
OUTPUT=$CONFIG
service_query '.services.po.restart == "no"' || fail "po restarts"
service_query '[.services | to_entries[] | select(.key != "po") | .value.restart] | all(. == "unless-stopped")' || fail "another service does not restart"
end

begin "the images are built with the core's CORE_REF, and compose refuses without one"
OUTPUT=$CONFIG
ref=$(env_value CORE_REF "$ROOT/.env.example")
jq -e --arg ref "$ref" '[.services.po, .services.deployer, .services.logwatch | .build.args.CORE_REF] | all(. == $ref)' <<< "$CONFIG" > /dev/null 2>&1 ||
  fail "CORE_REF is not passed to every built image"
grep -v '^CORE_REF=' "$ROOT/.env.example" > "$COPY/.env"
OUTPUT=$(compose_config)
STATUS=$?
cp "$ROOT/.env.example" "$COPY/.env"
[ "$STATUS" -ne 0 ] || fail "compose accepted a missing CORE_REF"
expect_output_has "CORE_REF"
end

finish
