#!/usr/bin/env bash
set -euo pipefail

case $0 in
  */*) HERE=${0%/*} ;;
  *) HERE=. ;;
esac
HERE=$(cd "$HERE" && pwd)
BIN=${LOOP_BIN:-${HERE%/*}/bin}
. "$BIN/lib.sh"

LOGS=${LOGS:-/logs}
[[ $LOGS =~ ^/[A-Za-z0-9_./-]*$ ]] || {
  echo "log: LOGS is not an absolute path" >&2
  exit 2
}
stream=$LOGS/po-stream.jsonl

if [ -n "${LOG_FOLLOW:-}" ]; then
  knob=$(loop_command LOG_FOLLOW) || exit 2
  follow=("$knob")
else
  follow=(tail -F)
fi

"${follow[@]}" "$stream" | jq -R -r --unbuffered '
  def lines($text): ($text | split("\n") | .[:3] | join("\n"));
  def result_text:
    if type == "string" then .
    elif type == "array" then [.[] | select(type == "object" and .type == "text") | .text] | join("\n")
    else "" end;
  fromjson?
  | select(type == "object")
  | try (if .type == "assistant" then
      ((.message.content? // []) | if type == "array" then . else [] end)[]
      | select(type == "object")
      | if .type == "text" then .text
        elif .type == "tool_use" then "→ \(.name)(\(.input | tojson | .[:200]))"
        else empty end
    elif .type == "user" then
      ((.message.content? // []) | if type == "array" then . else [] end)[]
      | select(type == "object" and .type == "tool_result")
      | "← " + lines(.content | result_text)
    elif .type == "rate_limit_event" and .rate_limit_info.status == "rejected" then
      (.rate_limit_info.resetsAt | if type == "number" then "[limit until \(strflocaltime("%H:%M"))]" else "[limit]" end)
    else empty end) catch empty'
