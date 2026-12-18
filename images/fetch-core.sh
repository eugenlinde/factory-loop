#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "$0")/../bin/lib.sh"

target=${1:-}
[[ $target =~ ^/[A-Za-z0-9._/-]+$ ]] || {
  echo "fetch-core: usage: fetch-core.sh ABSOLUTE_DIR" >&2
  exit 2
}
loop_env_check CORE_URL
url=${CORE_URL:-}
[[ ${CORE_REF:-} =~ ^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$ ]] || {
  echo "fetch-core: CORE_REF must be a tag vX.Y.Z or a 40-character commit of the core" >&2
  exit 2
}

export GIT_CONFIG_NOSYSTEM=1
git init -q "$target"
git -C "$target" fetch -q --depth 1 "$url" "$CORE_REF"
git -C "$target" checkout -q FETCH_HEAD
rm -rf "$target/.git"

[ -f "$target/factory/forge.sh" ] || {
  echo "fetch-core: $url at $CORE_REF is not the factory's core" >&2
  exit 1
}
echo "fetched $url at $CORE_REF"
