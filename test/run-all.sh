#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
FAILED=0

bash "$HERE/fetch-core.sh" || exit 1
export CORE=${CORE:-$ROOT/.core}

for test in "$HERE"/*.sh; do
  case $(basename "$test") in
    harness.sh | fetch-core.sh | run-all.sh | stack-app.sh) continue ;;
  esac
  echo "== $(basename "$test")"
  bash "$test" || FAILED=1
done

echo "== shellcheck"
shellcheck -x "$ROOT"/bin/* "$ROOT"/setup/*.sh "$ROOT"/po/*.sh "$ROOT"/deployer/*.sh "$ROOT"/logwatch/*.sh "$ROOT"/report/*.sh "$ROOT"/images/*.sh "$ROOT"/images/po/*.sh "$ROOT"/egress/*.sh "$ROOT"/stacks/*/factory/*.sh "$HERE"/*.sh "$HERE"/stubs/* || FAILED=1

[ "$FAILED" -eq 0 ]
