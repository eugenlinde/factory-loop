#!/usr/bin/env bash
set -euo pipefail

BIN=${LOOP_BIN:-/opt/loop/bin}
. "$BIN/lib.sh"
loop_claude_token || exit 2

PO_DIR=${PO_DIR:-/po}
JOURNAL=${JOURNAL:-/po/journal}
STATE=${STATE:-/state}
for name in PO_DIR JOURNAL STATE; do
  [[ ${!name} =~ ^/[A-Za-z0-9_./-]*$ ]] || {
    echo "entrypoint: $name is not an absolute path" >&2
    exit 2
  }
done

loop_env_check FORGE_URL APP_REPO PO_TOKEN || exit 2

owner=$FORGE_URL/$APP_REPO
retire="to delete that loop's state run docker compose -p loop-app down -v and docker compose down -v; to keep it, run this loop on another machine"
if [ -e "$STATE/app-repo" ]; then
  recorded=$(head -n 1 "$STATE/app-repo")
  [ "$recorded" = "$owner" ] || {
    echo "entrypoint: these volumes hold the loop of $recorded, not $owner; $retire" >&2
    exit 2
  }
elif [ -e "$STATE/session-id" ] || [ -e "$STATE/started-at" ] || [ -d "$JOURNAL/.git" ]; then
  echo "entrypoint: these volumes hold the state of a loop that did not record its repository; $retire" >&2
  exit 2
else
  printf '%s\n' "$owner" > "$STATE/app-repo"
fi

export GIT_CONFIG_NOSYSTEM=1
if [ ! -d "$JOURNAL/.git" ]; then
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: token $PO_TOKEN" \
    git clone -q --single-branch --branch journal "$FORGE_URL/$APP_REPO.git" "$JOURNAL" || {
    echo "entrypoint: cloning the branch journal of $APP_REPO failed; is it seeded, and can PO_TOKEN read it?" >&2
    exit 1
  }
fi

cd "$PO_DIR"
exec "$PO_DIR/run.sh"
