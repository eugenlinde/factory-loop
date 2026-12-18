#!/bin/bash -p
set -euo pipefail

/bin/mkdir -p /po/journal/qa/shots
cd /po/journal/qa/shots
exec /usr/bin/env -i PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin HOME=/tmp PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
  /usr/local/bin/node /usr/local/lib/node_modules/@playwright/mcp/cli.js --browser chromium --headless --isolated --ignore-roots --output-dir .
