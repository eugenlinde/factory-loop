#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../bin/lib.sh"

loop_env_check FORGE_URL APP_REPO DEPLOY_TOKEN || exit 2

status_dir=${STATUS:-}
logs_dir=${LOGS:-}
loop_dir=${LOOP_DIR:-/loop}
src_dir=${SRC_DIR:-/src}
path_pattern='^/[A-Za-z0-9._/-]+$'
for path in "$status_dir" "$logs_dir" "$loop_dir" "$src_dir"; do
  [[ $path =~ $path_pattern ]] || {
    echo "deploy: a path is missing or not absolute: $path" >&2
    exit 2
  }
done

poll=${LOOP_POLL_SECONDS:-60}
ls_seconds=${DEPLOY_LSREMOTE_SECONDS:-60}
fetch_seconds=${DEPLOY_FETCH_SECONDS:-300}
build_seconds=${DEPLOY_BUILD_SECONDS:-1200}
health_seconds=${DEPLOY_HEALTH_SECONDS:-120}
sleeper=$(loop_command LOOP_SLEEP sleep) || exit 2
once=${DEPLOY_ONCE:-}
for number in "$poll" "$health_seconds" "$ls_seconds" "$fetch_seconds" "$build_seconds"; do
  [[ $number =~ ^[0-9]{1,5}$ ]] || {
    echo "deploy: a timing knob is malformed" >&2
    exit 2
  }
done

deployed_file=$status_dir/deployed.json
deploy_log=$logs_dir/deploy.log
app_log=$logs_dir/app.log
pid_file=$status_dir/app-logs.pid
remote_url=$FORGE_URL/$APP_REPO.git
mkdir -p "$status_dir" "$logs_dir"
work_file=$(mktemp) || exit 1
trap 'rm -f "$work_file" "$status_dir"/.deployed.*' EXIT
rm -f "$pid_file"

note() {
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$deploy_log"
}

git_with_token() {
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: token $DEPLOY_TOKEN" \
    git "$@"
}

redact() {
  local text
  text=$(cat)
  printf '%s\n' "${text//"$DEPLOY_TOKEN"/***}"
}

error_tail() {
  local text
  text=$(tail -n 30 "$1" | tr -d '\000-\010\013-\037\177')
  printf '%s' "${text//"$DEPLOY_TOKEN"/***}"
}

record() {
  local sha=$1 ok=$2 error=$3 temp
  temp=$(mktemp "$status_dir/.deployed.XXXXXX") || {
    note "could not create a temporary status file"
    return 1
  }
  if jq -n --arg sha "$sha" --argjson ok "$ok" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg error "$error" \
    '{sha: $sha, ok: $ok, at: $at, error: $error}' > "$temp" && chmod 644 "$temp" && mv "$temp" "$deployed_file"; then
    return 0
  fi
  rm -f "$temp"
  note "could not write deployed.json for $sha"
  return 1
}

already_handled() {
  local known
  [ -f "$deployed_file" ] || return 1
  known=$(jq -r '.sha // empty' "$deployed_file" 2> /dev/null) || return 1
  [ "$known" = "$1" ]
}

run_step() {
  local name=$1 seconds=$2 status
  shift 2
  timeout "$seconds" "$@" >> "$work_file" 2>&1
  status=$?
  if [ "$status" -eq 124 ]; then
    echo "$name timed out after $seconds seconds" >> "$work_file"
  fi
  return "$status"
}

fetch_sha() {
  local sha=$1 status
  { [ -d "$src_dir/.git" ] || git init -q "$src_dir"; } >> "$work_file" 2>&1 || return 1
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: token $DEPLOY_TOKEN" \
    run_step "git fetch" "$fetch_seconds" git -C "$src_dir" fetch -q "$remote_url" "$sha"
  status=$?
  if [ "$status" -eq 124 ]; then
    return 1
  elif [ "$status" -ne 0 ]; then
    return 3
  fi
  git -C "$src_dir" checkout --force -q "$sha" >> "$work_file" 2>&1 || return 1
  git -C "$src_dir" clean -fdxq >> "$work_file" 2>&1 || return 1
}

wait_healthy() {
  local started=$SECONDS
  while :; do
    curl -fsS --max-time 5 http://loop-app:8080/health > /dev/null 2>&1 && return 0
    [ $((SECONDS - started)) -lt "$health_seconds" ] || return 1
    "$sleeper" 2
  done
}

follower_alive() {
  local pid=$1 args
  [[ $pid =~ ^[0-9]{1,9}$ ]] || return 1
  kill -0 "$pid" 2> /dev/null || return 1
  args=$(ps -o args= -p "$pid" 2> /dev/null) || return 1
  case $args in
    *"docker logs -f"*) return 0 ;;
  esac
  return 1
}

recorded_follower() {
  local pid
  [ -f "$pid_file" ] || return 1
  pid=$(cat "$pid_file")
  follower_alive "$pid" || return 1
  printf '%s\n' "$pid"
}

app_secrets() {
  local file=$loop_dir/app.env line value
  [ -f "$file" ] || return 0
  while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^[A-Za-z_][A-Za-z0-9_]*=(.*)$ ]] || continue
    value=${BASH_REMATCH[1]}
    value=${value%$'\r'}
    if [[ $value =~ ^\"(.*)\"$ || $value =~ ^\'(.*)\'$ ]]; then
      value=${BASH_REMATCH[1]}
    fi
    if [ "${#value}" -ge 8 ]; then
      printf '%s\n' "$value"
    fi
  done < "$file"
}

redact_secrets() {
  local line secret
  if [ "$#" -eq 0 ]; then
    cat
    return
  fi
  while IFS= read -r line || [ -n "$line" ]; do
    for secret in "$@"; do
      line=${line//"$secret"/***}
    done
    printf '%s\n' "$line"
  done
}

follow_app_logs() {
  local previous secret secrets=()
  if previous=$(recorded_follower); then
    kill "$previous" 2> /dev/null
  fi
  while IFS= read -r secret; do
    secrets+=("$secret")
  done < <(app_secrets)
  docker logs -f loop-app-app-1 > >(
    exec >> "$app_log" 2> /dev/null
    redact_secrets ${secrets[@]+"${secrets[@]}"}
  ) 2>&1 &
  echo $! > "$pid_file"
}

ensure_follower() {
  recorded_follower > /dev/null && return 0
  docker inspect loop-app-app-1 > /dev/null 2>&1 || return 0
  follow_app_logs
}

deploy() {
  local sha=$1 tail_text status
  : > "$work_file"
  note "deploying $sha"
  fetch_sha "$sha"
  status=$?
  if [ "$status" -eq 3 ]; then
    redact < "$work_file" >> "$deploy_log"
    note "fetch of $sha failed; trying again on the next pass"
    return 0
  fi
  if [ "$status" -ne 0 ]; then
    tail_text=$(error_tail "$work_file")
    note "fetch of $sha failed"
    record "$sha" false "$tail_text"
    return 0
  fi
  : > "$work_file"
  if ! APP_SRC=$src_dir/app run_step "docker compose build" "$build_seconds" \
    docker compose -p loop-app -f "$loop_dir/compose.app.yml" up -d --build; then
    tail_text=$(error_tail "$work_file")
    redact < "$work_file" >> "$deploy_log"
    note "build of $sha failed"
    record "$sha" false "$tail_text"
    return 0
  fi
  redact < "$work_file" >> "$deploy_log"
  follow_app_logs
  if wait_healthy; then
    note "deployed $sha"
    record "$sha" true ""
  else
    note "health check of $sha failed"
    record "$sha" false "the app did not answer /health within $health_seconds seconds"
  fi
}

pass() {
  local listing sha status
  ensure_follower
  listing=$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: token $DEPLOY_TOKEN" \
    timeout "$ls_seconds" git ls-remote "$remote_url" refs/heads/main 2> /dev/null)
  status=$?
  if [ "$status" -ne 0 ]; then
    if [ "$status" -eq 124 ]; then
      note "git ls-remote timed out after $ls_seconds seconds"
    else
      note "ls-remote failed"
    fi
    return 0
  fi
  sha=${listing%%[[:space:]]*}
  [[ $sha =~ ^[0-9a-f]{40}$ ]] || {
    note "ls-remote returned no valid commit"
    return 0
  }
  if already_handled "$sha"; then
    return 0
  fi
  deploy "$sha"
}

while :; do
  pass
  [ -z "$once" ] || exit 0
  "$sleeper" "$poll"
done
