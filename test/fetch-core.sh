#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)

if [ -n "${CORE:-}" ]; then
  echo "CORE is set; not fetching"
  exit 0
fi

: "${CORE_URL:?CORE_URL is not set}" "${CORE_REF:?CORE_REF is not set}"
[[ $CORE_URL =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._-]+)+$ ]] || { echo "CORE_URL is malformed" >&2; exit 2; }
[[ $CORE_REF =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]{0,99}$ ]] || { echo "CORE_REF is malformed" >&2; exit 2; }
target=${CORE_DIR:-$ROOT/.core}
[[ $target =~ ^(/[A-Za-z0-9_.][A-Za-z0-9_.-]*)+$ ]] && [[ ! $target =~ /\.\.?(/|$) ]] || { echo "CORE_DIR must be an absolute path" >&2; exit 2; }

rm -rf "$target"
if [[ $CORE_REF =~ ^[0-9a-f]{40}$ ]]; then
  git init -q "$target"
  git -C "$target" fetch -q --depth 1 "$CORE_URL" "$CORE_REF"
  git -C "$target" checkout -q FETCH_HEAD
else
  git clone --quiet --depth 1 --branch "$CORE_REF" "$CORE_URL" "$target"
fi
echo "fetched $CORE_URL at $CORE_REF"
