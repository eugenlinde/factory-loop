#!/usr/bin/env bash
set -euo pipefail

. "$(dirname "$0")/../../bin/lib.sh"

po=${1:-}
stacks=${2:-}
[ -d "$po" ] && [ -d "$stacks" ] || {
  echo "render: usage: render.sh PO_DIR STACKS_DIR" >&2
  exit 2
}
loop_env_check STACK EGRESS_HOSTS
stack_name=${STACK:-}
hosts=${EGRESS_HOSTS:-}
facts_file=$stacks/$stack_name/po.md
[ -s "$facts_file" ] || {
  echo "render: $facts_file is missing" >&2
  exit 2
}

facts=$(< "$facts_file")
names=()
[ "$hosts" = none ] || IFS=, read -r -a names <<< "$hosts"
last=$((${#names[@]} - 1))
listed=""
for index in ${names[@]+"${!names[@]}"}; do
  item="\`${names[$index]}\`"
  if [ "$index" -eq 0 ]; then
    listed="only $item"
  elif [ "$index" -eq "$last" ]; then
    listed="$listed and $item"
  else
    listed="$listed, $item"
  fi
done
[ -n "$listed" ] || listed="no host outside it"

for name in CLAUDE.md START.md; do
  file=$po/$name
  text=$(< "$file")
  text=${text//@STACK_FACTS@/"$facts"}
  text=${text//@EGRESS_HOSTS@/"$listed"}
  printf '%s\n' "$text" > "$file"
  left=$(grep -oE '@[A-Z_]+@' "$file" | sort -u | paste -sd ' ' -) || true
  [ -z "$left" ] || {
    echo "render: $name still holds $left" >&2
    exit 1
  }
done
