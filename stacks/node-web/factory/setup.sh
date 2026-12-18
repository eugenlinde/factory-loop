#!/usr/bin/env bash
set -uo pipefail

(cd app && npm ci --ignore-scripts) || echo "The libraries could not be installed"
exit 0
