if [ -e /proc/self/status ]; then
  _loop_euid=$(/usr/bin/awk '$1 == "Uid:" { print $3; exit }' /proc/self/status 2> /dev/null)
else
  _loop_euid=$(/usr/bin/id -u 2> /dev/null)
fi
case $_loop_euid in
  '' | *[!0-9]*)
    echo "loop: the effective uid cannot be read" >&2
    exit 2
    ;;
esac
_loop_as_po=0
_loop_po_entry=$(/usr/bin/awk -F: '$1 == "po" { print $3 ":" $6; exit }' /etc/passwd 2> /dev/null)
if [ -n "$_loop_po_entry" ]; then
  case $_loop_po_entry in
    [0-9]*:/[A-Za-z0-9._/-]*) ;;
    *)
      echo "loop: the po user's entry in /etc/passwd cannot be read" >&2
      exit 2
      ;;
  esac
  case ${_loop_po_entry%%:*}:${_loop_po_entry#*:} in
    *[!0-9]*:* | *:*[!A-Za-z0-9._/-]*)
      echo "loop: the po user's entry in /etc/passwd cannot be read" >&2
      exit 2
      ;;
  esac
  [ "${_loop_po_entry%%:*}" != "$_loop_euid" ] || _loop_as_po=1
fi
if [ "$_loop_as_po" = 1 ]; then
  _loop_forge_url=$(< /etc/loop/forge-url)
  _loop_clean=(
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
  )
  _loop_now=$(/usr/bin/env -u _ -u PWD -u OLDPWD -u SHLVL -u LOOP_CLEAN /usr/bin/env -0 | /usr/bin/env -i LC_ALL=C /usr/bin/sort -z | /usr/bin/od -An -tx1 -v)
  _loop_want=$(printf '%s\0' "${_loop_clean[@]}" | /usr/bin/env -i LC_ALL=C /usr/bin/sort -z | /usr/bin/od -An -tx1 -v)
  if [ "$_loop_now" != "$_loop_want" ]; then
    if [ "${LOOP_CLEAN-}" = 1 ]; then
      echo "loop: the environment is not the clean one after the clean exec" >&2
      exit 2
    fi
    case $0 in
      */*) ;;
      *)
        echo "loop: $0 cannot be run again in a clean environment" >&2
        exit 2
        ;;
    esac
    exec /usr/bin/env -i "${_loop_clean[@]}" LOOP_CLEAN=1 /bin/bash -p "$0" "$@"
  fi
  unset LOOP_CLEAN
  { PO_TOKEN=$(< /run/secrets/forge_token); } 2> /dev/null || PO_TOKEN=""
fi

if [ -n "${FORGE_URL:-}" ]; then
  FORGE_URL=${FORGE_URL%/}
fi

_loop_refuse() {
  echo "$1" >&2
  return 2
}

_loop_pattern() {
  case $1 in
    issue) printf '%s\n' '^[1-9][0-9]{0,6}$' ;;
    feature) printf '%s\n' '^F[0-9]{2,3}$' ;;
    owner-feature) printf '%s\n' '^(F[0-9]{2,3}|ALL)$' ;;
    sha) printf '%s\n' '^[0-9a-f]{40}$' ;;
    repo) printf '%s\n' '^[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}/[A-Za-z0-9_][A-Za-z0-9_.-]{0,99}$' ;;
    url) printf '%s\n' '^https?://[A-Za-z0-9._:-]+(/[A-Za-z0-9._/-]*)?$' ;;
    ref) printf '%s\n' '^[A-Za-z0-9_][A-Za-z0-9_./-]{0,99}$' ;;
    line) printf '%s\n' '^[^[:cntrl:]]{1,200}$' ;;
    secret) printf '%s\n' '^[^[:space:]]+$' ;;
    coreurl) printf '%s\n' '^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._-]+)+$' ;;
    stack) printf '%s\n' '^node-web$' ;;
    hosts) printf '%s\n' '^none$|^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+(,[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+)*$' ;;
    *) return 1 ;;
  esac
}

loop_valid() {
  local kind=${1:-} value=${2-} pattern
  pattern=$(_loop_pattern "$kind") || _loop_refuse "loop: unknown kind: $kind" || return 2
  [[ $value =~ $pattern ]] || _loop_refuse "loop: not a valid $kind: $value" || return 2
}

_loop_kind_of_variable() {
  case $1 in
    FORGE_URL) printf '%s\n' url ;;
    APP_REPO) printf '%s\n' repo ;;
    CORE_URL) printf '%s\n' coreurl ;;
    CORE_REF) printf '%s\n' ref ;;
    STACK) printf '%s\n' stack ;;
    EGRESS_HOSTS) printf '%s\n' hosts ;;
    PO_TOKEN | DEPLOY_TOKEN | CLAUDE_CODE_OAUTH_TOKEN) printf '%s\n' secret ;;
    *) return 1 ;;
  esac
}

loop_env_check() {
  local name kind value pattern
  for name in "$@"; do
    kind=$(_loop_kind_of_variable "$name") || {
      echo "loop: unknown variable: $name" >&2
      return 2
    }
    value=${!name:-}
    [ -n "$value" ] || {
      echo "loop: $name is not set" >&2
      return 2
    }
    pattern=$(_loop_pattern "$kind")
    [[ $value =~ $pattern ]] || {
      echo "loop: $name is malformed" >&2
      return 2
    }
  done
}

loop_claude_token() {
  local value=""
  if [ "$_loop_as_po" = 1 ]; then
    { value=$(< /run/secrets/claude_token); } 2> /dev/null || value=""
    CLAUDE_CODE_OAUTH_TOKEN=$value
  fi
  [ -n "${CLAUDE_CODE_OAUTH_TOKEN-}" ] || {
    echo "loop: CLAUDE_CODE_OAUTH_TOKEN is not set" >&2
    return 2
  }
  loop_env_check CLAUDE_CODE_OAUTH_TOKEN
}

loop_test_escape() {
  [ "${LOOP_TEST:-}" = 1 ] || return 1
  [ "$_loop_as_po" != 1 ]
}

_loop_root_only() {
  local path=$1 found
  [ -e "$path" ] || return 1
  found=$(find "$path" -maxdepth 0 -user 0 ! -perm -020 ! -perm -002 2> /dev/null) || return 1
  [ -n "$found" ] || return 1
  [ "$_loop_euid" = 0 ] || [ ! -w "$path" ]
}

loop_core_check() {
  local core=${CORE:-/core} path
  loop_test_escape && return 0
  for path in "$core" "$core/factory" "$core/factory/forge.sh"; do
    _loop_root_only "$path" || {
      echo "loop: $path is not owned by root or is writable by others than root; refusing to load the core" >&2
      return 2
    }
  done
}

loop_forge() {
  local mode=${1:-} core=${CORE:-/core}
  loop_env_check FORGE_URL PO_TOKEN || return 2
  [ -f "$core/factory/forge.sh" ] || {
    echo "loop: $core/factory/forge.sh not found" >&2
    return 1
  }
  case $mode in
    '') loop_core_check || return 2 ;;
    host)
      [ "$_loop_as_po" != 1 ] || {
        echo "loop: the po user cannot skip the core check" >&2
        return 2
      }
      ;;
    *)
      echo "loop: unknown loop_forge mode: $mode" >&2
      return 2
      ;;
  esac
  export GITHUB_SERVER_URL=$FORGE_URL FACTORY_TOKEN=$PO_TOKEN
  . "$core/factory/forge.sh"
}

loop_command() {
  local name=${1:-} fallback=${2:-} value
  [[ $name =~ ^[A-Z][A-Z_]{0,40}$ ]] || _loop_refuse "loop: bad knob name" || return 2
  value=${!name:-$fallback}
  case $value in
    sleep | echo | cat) ;;
    *)
      if ! loop_test_escape || [[ ! $value =~ ^/[A-Za-z0-9._/-]+$ ]]; then
        echo "loop: $name is not sleep, echo or cat" >&2
        return 2
      fi
      ;;
  esac
  printf '%s\n' "$value"
}

loop_event() {
  local tool=${1:-} result=${2:-} extra=${3:-'{}'} journal=${JOURNAL:-/po/journal} line
  [[ $tool =~ ^[a-z0-9][a-z0-9-]{0,40}$ ]] || _loop_refuse "loop: bad tool name" || return 2
  [[ $result =~ ^[A-Za-z0-9_-]{1,40}$ ]] || _loop_refuse "loop: bad result" || return 2
  line=$(jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg tool "$tool" --arg result "$result" \
    --argjson seconds "$SECONDS" --argjson extra "$extra" \
    'if ($extra | type) != "object" then error("extra is not an object") else {at: $at, tool: $tool, result: $result, seconds: $seconds} + $extra end' 2> /dev/null) ||
    _loop_refuse "loop: event extra is not a JSON object" || return 2
  mkdir -p "$journal"
  printf '%s\n' "$line" >> "$journal/events.jsonl"
}

loop_feature_of_issue() {
  local issue=${1:-} events=${JOURNAL:-/po/journal}/events.jsonl feature
  loop_valid issue "$issue" || return 2
  [ -f "$events" ] || return 0
  feature=$(jq -rs --argjson issue "$issue" \
    '[.[] | select((.tool == "po-issue-open" or .tool == "po-approve") and .result == "ok" and .issue == $issue)] | last | .feature // empty' "$events") || return 1
  printf '%s\n' "$feature"
}

loop_for_owner() {
  jq -e '[.labels[]?.name] | index("needs-owner") != null' <<< "$1" > /dev/null
}
