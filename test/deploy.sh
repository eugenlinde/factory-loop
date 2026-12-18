#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OTHER=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
TOKEN=tok-secret-123

setup() {
  begin "$1"
  D_STATUS="$CASE_DIR/status"
  D_LOGS="$CASE_DIR/logs"
  D_SRC="$CASE_DIR/src"
  mkdir -p "$D_STATUS" "$D_LOGS" "$D_SRC"
  STUB_GIT_LS_REMOTE=$(printf '%s\trefs/heads/main' "$SHA")
  export STUB_GIT_LS_REMOTE
  unset STUB_GIT_FAIL_ON STUB_DOCKER_UP_EXIT STUB_DOCKER_UP_OUTPUT STUB_TIMEOUT_EXPIRE_ON STUB_DOCKER_NO_CONTAINER STUB_DOCKER_LOGS_SLEEP STUB_DOCKER_LOGS_OUTPUT
}

deploy() {
  OUTPUT=$(env -i PATH="$HERE/stubs:$PATH" STUB_LOG="$STUB_LOG" STUB_API_DIR="$STUB_API_DIR" \
    STUB_GIT_LS_REMOTE="${STUB_GIT_LS_REMOTE:-}" STUB_GIT_FAIL_ON="${STUB_GIT_FAIL_ON:-}" \
    STUB_DOCKER_UP_EXIT="${STUB_DOCKER_UP_EXIT:-}" STUB_DOCKER_UP_OUTPUT="${STUB_DOCKER_UP_OUTPUT:-}" \
    STUB_API_FAIL_ON="${STUB_API_FAIL_ON:-}" STUB_TIMEOUT_EXPIRE_ON="${STUB_TIMEOUT_EXPIRE_ON:-}" \
    STUB_DOCKER_NO_CONTAINER="${STUB_DOCKER_NO_CONTAINER:-}" STUB_DOCKER_LOGS_SLEEP="${STUB_DOCKER_LOGS_SLEEP:-}" STUB_DOCKER_LOGS_OUTPUT="${STUB_DOCKER_LOGS_OUTPUT:-}" \
    FORGE_URL=https://forge.test APP_REPO=owner/app DEPLOY_TOKEN="$TOKEN" \
    STATUS="$D_STATUS" LOGS="$D_LOGS" LOOP_DIR=/loop SRC_DIR="$D_SRC" \
    LOOP_TEST=1 LOOP_SLEEP="$TRUE_BIN" LOOP_POLL_SECONDS=0 DEPLOY_HEALTH_SECONDS="${DEPLOY_HEALTH_SECONDS:-0}" DEPLOY_ONCE=1 \
    "$@" bash "$ROOT/deployer/deploy.sh" 2>&1)
  STATUS=$?
  sleep 0.2
}

expect_json() {
  if ! jq -e "$1" "$D_STATUS/deployed.json" > /dev/null 2>&1; then
    fail "deployed.json does not satisfy: $1"
  fi
}

echo "deploy"

setup "a new sha is fetched, built, health-checked and reported ok"
deploy
expect_status 0
expect_json ".sha == \"$SHA\" and .ok == true and .error == \"\" and (.at | test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$\"))"
grep -qF "git ls-remote https://forge.test/owner/app.git refs/heads/main" "$STUB_LOG" || fail "no ls-remote"
grep -qF "fetch -q https://forge.test/owner/app.git $SHA" "$STUB_LOG" || fail "no fetch of the sha"
grep -qF "checkout --force -q $SHA" "$STUB_LOG" || fail "no forced checkout"
grep -qF "clean -fdxq" "$STUB_LOG" || fail "no clean"
grep -qF "docker compose -p loop-app -f /loop/compose.app.yml up -d --build" "$STUB_LOG" || fail "no compose up"
grep -qF "APP_SRC=$D_SRC/app" "$STUB_LOG" || fail "APP_SRC wrong"
grep -qF "docker logs -f loop-app-app-1" "$STUB_LOG" || fail "no log follower"
grep -qF "GET /http://loop-app:8080/health" "$STUB_LOG" || fail "no health check"
[ -n "$(find "$D_STATUS/deployed.json" -perm 644)" ] || fail "the PO's user cannot read deployed.json"
[ -s "$D_STATUS/app-logs.pid" ] || fail "no follower pid"
[ -s "$D_LOGS/deploy.log" ] || fail "no deploy.log"
for leftover in "$D_STATUS"/.deployed.*; do
  [ ! -e "$leftover" ] || fail "temp file left behind"
done
end

setup "a FORGE_URL with a trailing slash fetches from a URL without a double slash"
deploy FORGE_URL=https://forge.test/
expect_status 0
grep -qF "fetch -q https://forge.test/owner/app.git $SHA" "$STUB_LOG" || fail "the fetch URL is not normalised"
grep -qF "ls-remote https://forge.test/owner/app.git" "$STUB_LOG" || fail "the ls-remote URL is not normalised"
end

setup "the token is never in a URL, argv, a log or the report"
deploy
if grep -qF "$TOKEN" "$STUB_LOG"; then fail "token in the stub log"; fi
if grep -rqF "$TOKEN" "$D_LOGS" "$D_STATUS"; then fail "token in logs or status"; fi
end

setup "a failing docker compose writes ok false with the last 30 lines, control characters removed"
export STUB_DOCKER_UP_EXIT=1
export STUB_DOCKER_NO_CONTAINER=1
BULK=""
for i in $(seq 1 40); do BULK="$BULK$(printf 'line %s\\a' "$i")\\n"; done
export STUB_DOCKER_UP_OUTPUT="${BULK}leaked $TOKEN"
deploy
expect_status 0
expect_json ".sha == \"$SHA\" and .ok == false"
expect_json '.error | contains("line 40") and (contains("line 10") | not) and (contains("\u0007") | not)'
expect_json '.error | contains("tok-secret") | not'
expect_json '(.error | split("\n") | length) <= 30'
if grep -qF "logs -f" "$STUB_LOG"; then fail "follower started after a failed build"; fi
end

setup "a health timeout writes ok false"
export STUB_API_FAIL_ON="GET /http://loop-app:8080/health"
deploy
expect_status 0
expect_json ".sha == \"$SHA\" and .ok == false and (.error | contains(\"/health\"))"
unset STUB_API_FAIL_ON
end

setup "a health check that recovers within the window is ok after several probes"
HEALTH_KEY="$STUB_API_DIR/$(printf '%s' "GET /http://loop-app:8080/health" | tr -c 'A-Za-z0-9._-' '_')"
answer_seq "GET /http://loop-app:8080/health" "" "" ""
echo 22 > "$HEALTH_KEY.1.exit"
echo 22 > "$HEALTH_KEY.2.exit"
deploy DEPLOY_HEALTH_SECONDS=10
expect_json ".ok == true"
[ "$(grep -c 'GET /http://loop-app:8080/health' "$STUB_LOG")" -eq 3 ] || fail "expected 3 health probes"
end

setup "a health check that never succeeds is retried until the window closes, then ok false"
export STUB_API_FAIL_ON="GET /http://loop-app:8080/health"
deploy DEPLOY_HEALTH_SECONDS=1
expect_json ".ok == false and (.error | contains(\"/health\"))"
[ "$(grep -c 'GET /http://loop-app:8080/health' "$STUB_LOG")" -gt 1 ] || fail "health was probed only once"
unset STUB_API_FAIL_ON
end

setup "a build timeout writes ok false naming the step"
export STUB_TIMEOUT_EXPIRE_ON="compose"
deploy
expect_json ".sha == \"$SHA\" and .ok == false and (.error | contains(\"docker compose build timed out\"))"
grep -qF "timeout 1200 docker compose" "$STUB_LOG" || fail "build not wrapped in the default timeout"
end

setup "a fetch timeout writes ok false naming the step and builds nothing"
export STUB_TIMEOUT_EXPIRE_ON="fetch"
deploy DEPLOY_FETCH_SECONDS=7
expect_json ".sha == \"$SHA\" and .ok == false and (.error | contains(\"git fetch timed out after 7 seconds\"))"
expect_no_log "docker compose"
end

setup "an ls-remote timeout does nothing and is noted"
export STUB_TIMEOUT_EXPIRE_ON="ls-remote"
deploy
expect_status 0
expect_no_log "compose"
[ ! -e "$D_STATUS/deployed.json" ] || fail "deployed.json written"
grep -q "ls-remote timed out" "$D_LOGS/deploy.log" || fail "timeout not noted"
end

setup "the compose output in deploy.log is redacted"
export STUB_DOCKER_UP_OUTPUT="leaked $TOKEN here"
deploy
if grep -qF "$TOKEN" "$D_LOGS/deploy.log"; then fail "token in deploy.log"; fi
end

setup "a deployer restart re-attaches the log follower when the container exists"
printf '{"sha":"%s","ok":true,"at":"2026-01-01T00:00:00Z","error":""}\n' "$SHA" > "$D_STATUS/deployed.json"
echo 99999999 > "$D_STATUS/app-logs.pid"
deploy
expect_no_log "compose"
grep -qF "docker logs -f loop-app-app-1" "$STUB_LOG" || fail "follower not re-attached"
end

setup "no follower is attached when the app container does not exist"
printf '{"sha":"%s","ok":true,"at":"2026-01-01T00:00:00Z","error":""}\n' "$SHA" > "$D_STATUS/deployed.json"
export STUB_DOCKER_NO_CONTAINER=1
deploy
if grep -qF "logs -f" "$STUB_LOG"; then fail "follower attached without a container"; fi
end

setup "an unchanged sha does nothing"
printf '{"sha":"%s","ok":true,"at":"2026-01-01T00:00:00Z","error":""}\n' "$SHA" > "$D_STATUS/deployed.json"
deploy
expect_status 0
expect_no_log "compose"
expect_no_log "fetch"
expect_json ".at == \"2026-01-01T00:00:00Z\""
end

setup "a failed sha is not deployed again"
printf '{"sha":"%s","ok":false,"at":"2026-01-01T00:00:00Z","error":"boom"}\n' "$SHA" > "$D_STATUS/deployed.json"
deploy
expect_no_log "compose"
expect_json ".error == \"boom\""
end

setup "a new commit after a failed one is deployed"
printf '{"sha":"%s","ok":false,"at":"2026-01-01T00:00:00Z","error":"boom"}\n' "$OTHER" > "$D_STATUS/deployed.json"
deploy
expect_json ".sha == \"$SHA\" and .ok == true"
end

setup "a failed fetch is noted, not recorded, and tried again on the next pass"
export STUB_GIT_FAIL_ON=" fetch "
deploy
expect_status 0
expect_no_log "compose"
[ ! -e "$D_STATUS/deployed.json" ] || fail "deployed.json written"
grep -qF "fetch of $SHA failed; trying again on the next pass" "$D_LOGS/deploy.log" || fail "the failure was not noted"
grep -qF "stub failure" "$D_LOGS/deploy.log" || fail "the error was not noted"
unset STUB_GIT_FAIL_ON
deploy
expect_json ".sha == \"$SHA\" and .ok == true"
end

setup "a failed checkout after the fetch is recorded"
export STUB_GIT_FAIL_ON=" checkout "
deploy
expect_json ".sha == \"$SHA\" and .ok == false and (.error | contains(\"stub failure\"))"
expect_no_log "compose"
end

setup "a malformed ls-remote sha is ignored"
STUB_GIT_LS_REMOTE=$(printf 'not-a-sha\trefs/heads/main')
export STUB_GIT_LS_REMOTE
deploy
expect_status 0
expect_no_log "compose"
[ ! -e "$D_STATUS/deployed.json" ] || fail "deployed.json written"
end

setup "a failing ls-remote does nothing"
export STUB_GIT_FAIL_ON="ls-remote"
deploy
expect_status 0
expect_no_log "compose"
end

setup "the previous log follower is killed before the next starts"
export STUB_DOCKER_LOGS_SLEEP=1
deploy
sleep 0.3
FIRST=$(grep '^logs-pid ' "$STUB_LOG" | sed -n 1p | cut -d' ' -f2)
SECOND=$(grep '^logs-pid ' "$STUB_LOG" | sed -n 2p | cut -d' ' -f2)
[ -n "$FIRST" ] && [ -n "$SECOND" ] || fail "two followers were not started"
if kill -0 "$FIRST" 2> /dev/null; then fail "old follower still running"; kill "$FIRST"; fi
if ! kill -0 "$SECOND" 2> /dev/null; then fail "new follower not running"; fi
[ "$(cat "$D_STATUS/app-logs.pid")" = "$SECOND" ] || fail "pid not the new follower"
kill "$SECOND" 2> /dev/null
end

setup "app.env values of 8 characters or more are replaced by *** in app.log, literally"
mkdir -p "$CASE_DIR/loop"
cat > "$CASE_DIR/loop/app.env" <<'ENV'
# a comment
OPENROUTER_API_KEY=sk-or-secret-value-1234
LLM_MODEL=short
EMPTY=
QUOTED="quoted-secret-999"
PATTERN=a.b*c+d[x]
ENV
export STUB_DOCKER_NO_CONTAINER=1
export STUB_DOCKER_LOGS_OUTPUT='key sk-or-secret-value-1234 used with short\nother quoted-secret-999 line\na.b*c+d[x] but not aXbbcdx\n\nno newline at the end'
deploy LOOP_DIR="$CASE_DIR/loop"
sleep 0.3
expected=$(printf '%s\n' 'key *** used with short' 'other *** line' '*** but not aXbbcdx' '' 'no newline at the end')
[ "$(cat "$D_LOGS/app.log" 2> /dev/null)" = "$expected" ] || fail "app.log is '$(cat "$D_LOGS/app.log" 2> /dev/null)'"
end

setup "app.log is written unchanged when there is no app.env"
export STUB_DOCKER_NO_CONTAINER=1
export STUB_DOCKER_LOGS_OUTPUT='plain line one\nplain line two'
deploy LOOP_DIR="$CASE_DIR/nothing"
sleep 0.3
[ "$(cat "$D_LOGS/app.log" 2> /dev/null)" = "$(printf '%s\n' 'plain line one' 'plain line two')" ] || fail "app.log is '$(cat "$D_LOGS/app.log" 2> /dev/null)'"
end

setup "a stale pid file is removed at startup and never kills an unrelated process"
sleep 30 &
OTHER_PID=$!
disown "$OTHER_PID"
echo "$OTHER_PID" > "$D_STATUS/app-logs.pid"
deploy
if ! kill -0 "$OTHER_PID" 2> /dev/null; then fail "unrelated process was killed"; fi
[ "$(cat "$D_STATUS/app-logs.pid")" != "$OTHER_PID" ] || fail "stale pid kept"
kill "$OTHER_PID" 2> /dev/null
end

setup "a malformed environment exits 2"
deploy APP_REPO=nope
expect_status 2
expect_output_has APP_REPO
expect_no_log "git"
end

setup "a relative path exits 2"
deploy LOGS=logs
expect_status 2
end

setup "compose.app.yml has no ports, no socket, no host mounts, and restarts"
yml="$ROOT/app-config/compose.app.yml"
if grep -qE '^\s*ports:' "$yml"; then fail "ports present"; fi
if grep -qE 'docker\.sock|/var/run' "$yml"; then fail "docker socket present"; fi
grep -qE '^\s*restart: unless-stopped$' "$yml" || fail "no restart policy"
grep -qE '^\s*-\s*app-data:/data$' "$yml" || fail "no named volume"
if grep -E '^\s*-\s*[^ ]+:[^ ]+' "$yml" | grep -vE '^\s*-\s*(app-data:/data|no-new-privileges:true)$' | grep -q .; then fail "another volume entry"; fi
grep -qF "build: \${APP_SRC}" "$yml" || fail "no build"
grep -qE '^\s*-\s*ALL$' "$yml" || fail "capabilities not dropped"
grep -qE '^\s*cap_drop:' "$yml" || fail "no cap_drop"
grep -qF "no-new-privileges:true" "$yml" || fail "no no-new-privileges"
if grep -qE '^\s*read_only:' "$yml"; then fail "read_only set"; fi
grep -qF 'env_file: /loop/app.env' "$yml" || fail "no env_file"
grep -qF 'HTTPS_PROXY: http://egress:8888' "$yml" || fail "no https proxy"
grep -qF 'NODE_USE_ENV_PROXY: "1"' "$yml" || fail "no node proxy"
grep -qE '^\s*external: true$' "$yml" || fail "network not external"
end

finish
