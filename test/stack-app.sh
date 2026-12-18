#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

NODE_IMAGE=node:24-slim
HEALTH_SECONDS=120
STACKS=(node-web)
CONTAINER=""
IMAGE=""

cleanup() {
  [ -z "$CONTAINER" ] || docker rm -f "$CONTAINER" > /dev/null 2>&1
  [ -z "$IMAGE" ] || docker rmi -f "$IMAGE" > /dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "stack-app.sh"

if ! docker info > /dev/null 2>&1; then
  echo "skipped: Docker is not running"
  exit 0
fi

for stack in "${STACKS[@]}"; do
  source_dir=$ROOT/stacks/$stack/app
  pack=$CORE/stacks/$stack
  copy=$WORK/$stack
  mkdir -p "$copy"
  tar -C "$source_dir" --exclude node_modules --exclude dist -cf - . | tar -C "$copy" -xf -

  begin "$stack: npm ci, the core pack's checks and typecheck pass on $NODE_IMAGE"
  checks=$(sed -n 's/^checks=//p' "$pack/pack.conf" 2>/dev/null)
  [ -n "$checks" ] || fail "the core has no pack $stack"
  OUTPUT=$(docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e CHECKS="$checks" \
    -v "$copy:/app" -v "$pack:/pack:ro" -w /app "$NODE_IMAGE" \
    bash -c 'set -e; npm ci --no-audit --no-fund; for check in $CHECKS; do bash /pack/check.sh "$check"; done; npm run --silent typecheck' 2>&1)
  STATUS=$?
  expect_status 0
  end

  begin "$stack: the image builds"
  IMAGE=loop-stack-app-$stack:$$
  OUTPUT=$(docker build -q -t "$IMAGE" "$source_dir" 2>&1)
  STATUS=$?
  expect_status 0
  end

  begin "$stack: the container answers GET /health with 200 and {\"ok\":true} within $HEALTH_SECONDS seconds"
  CONTAINER=$(docker run -d -p 127.0.0.1::8080 "$IMAGE" 2>&1) || fail "the container did not start: $CONTAINER"
  port=$(docker port "$CONTAINER" 8080/tcp 2> /dev/null | head -n 1 | sed 's/.*://')
  code=""
  body=$WORK/health
  for _ in $(seq 1 "$HEALTH_SECONDS"); do
    code=$(curl -s -o "$body" -w '%{http_code}' "http://127.0.0.1:$port/health" 2> /dev/null)
    [ "$code" = 200 ] && break
    sleep 1
  done
  if [ "$code" != 200 ] || ! jq -e '.ok == true' "$body" > /dev/null 2>&1; then
    fail "GET /health answered '$code' $(head -c 200 "$body" 2> /dev/null)"
    docker logs "$CONTAINER" 2>&1 | tail -n 20 | sed 's/^/       | /'
  fi
  docker rm -f "$CONTAINER" > /dev/null 2>&1
  docker rmi -f "$IMAGE" > /dev/null 2>&1
  CONTAINER=""
  IMAGE=""
  end
done

finish
