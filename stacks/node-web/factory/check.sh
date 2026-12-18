#!/usr/bin/env bash
set -uo pipefail

case ${1:-} in
  --list)
    echo typecheck
    exit 0
    ;;
  typecheck) ;;
  *)
    echo "factory: unknown check: ${1:-}" >&2
    exit 2
    ;;
esac

log=$(mktemp "${TMPDIR:-/tmp}/factory-typecheck.XXXXXX")
trap 'rm -f "$log"' EXIT

cd "$(dirname "$0")/../app" || exit 2
if ! npm run --silent typecheck > "$log" 2>&1; then
  echo "FAIL typecheck"
  tail -n 30 "$log"
  exit 1
fi
echo "ok typecheck"
