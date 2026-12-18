#!/usr/bin/env bash
set -euo pipefail

label='[a-z0-9]([a-z0-9-]*[a-z0-9])?'
host="$label(\\.$label)+"
hosts=${1:-}
[ "$hosts" != none ] || exit 0
[[ $hosts =~ ^$host(,$host)*$ ]] || {
  echo "egress: EGRESS_HOSTS must be host names separated by commas, or none" >&2
  exit 2
}

IFS=, read -r -a names <<< "$hosts"
for name in "${names[@]}"; do
  printf '^%s$\n' "${name//./\\.}"
done
