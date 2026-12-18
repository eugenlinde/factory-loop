#!/usr/bin/env bash
set -euo pipefail

case $0 in
  */*) HERE=${0%/*} ;;
  *) HERE=. ;;
esac
HERE=$(cd "$HERE" && pwd)
BIN=${LOOP_BIN:-${HERE%/*}/bin}
. "$BIN/lib.sh"
. "$BIN/count.sh"

JOURNAL=${JOURNAL:-/po/journal}
LOGS=${LOGS:-/logs}
export JOURNAL LOGS

for name in JOURNAL LOGS; do
  [[ ${!name} =~ ^/[A-Za-z0-9_./-]*$ ]] || {
    echo "report: $name is not an absolute path" >&2
    exit 2
  }
done
loop_env_check FORGE_URL APP_REPO PO_TOKEN
loop_forge

raw_events=$JOURNAL/events.jsonl
stream=$LOGS/po-stream.jsonl
[ -f "$raw_events" ] || raw_events=/dev/null
[ -f "$stream" ] || stream=/dev/null

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

jq -cR 'fromjson?
  | select(type == "object" and (.tool | type) == "string"
      and (.at | type) == "string" and (.at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]+)?Z$")))
  | . + {seconds: (if (.seconds | type) == "number" then .seconds else 0 end)}
  | if (.feature | type) != "string" then del(.feature) else . end' "$raw_events" > "$work/events.jsonl" || true
events=$work/events.jsonl
total_lines=$(grep -c . "$raw_events" || true)
kept_lines=$(grep -c . "$events" || true)
skipped=$((total_lines - kept_lines))
bot=$(forge_bot_name)

jq -nR 'reduce (inputs | fromjson? | select(type == "object" and .type == "assistant" and (.message.usage? | type) == "object")) as $line ({};
    .[($line.message.id // ("line" + (input_line_number | tostring)))] = {
      at: (if ($line.loop_at | type) == "string" and ($line.loop_at | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) then $line.loop_at else null end),
      tokens: ([$line.message.usage.input_tokens, $line.message.usage.output_tokens,
        $line.message.usage.cache_creation_input_tokens, $line.message.usage.cache_read_input_tokens]
        | map(if type == "number" then . else 0 end) | add)}
  ) | [.[]]' "$stream" > "$work/tokens.json"

numbers=$(jq -rs '[.[] | (.issue, .pr) | select(type == "number")] | unique | .[]' "$events")

: > "$work/comments.jsonl"
for number in $numbers; do
  loop_valid issue "$number" 2> /dev/null || continue
  if thread=$(forge_issue_view "$APP_REPO" "$number" comments 2> /dev/null); then
    jq -c --argjson n "$number" --arg bot "$bot" \
      '{n: $n, comments: [.comments[] | select(.author.login == $bot) | .body]}' <<< "$thread" >> "$work/comments.jsonl"
  else
    jq -cn --argjson n "$number" '{n: $n, unavailable: true}' >> "$work/comments.jsonl"
  fi
done

owners_ok=true
owners=$(forge_issues_labelled "$APP_REPO" needs-owner 2> /dev/null) || {
  owners_ok=false
  owners='[]'
}
printf '%s\n' "$owners" > "$work/owners.json"

report_program() {
  cat <<'JQ'
def r2:
  (. * 100 + 0.000001 | round) as $c
  | "\($c / 100 | floor).\(($c % 100) | tostring | if length < 2 then "0" + . else . end)";
def esc: gsub("\\|"; "\\|") | gsub("[\\r\\n]+"; " ");
def order: sort_by(if test("^F[0-9]+$") then [0, (.[1:] | tonumber), ""] else [1, 0, .] end);
def usage($body):
  {cost: ([$body | capture("estimated \\$(?<c>[0-9.]+)") | .c | tonumber? ] | add // 0),
   turns: ([$body | capture("(?<n>[0-9]+) turns") | .n | tonumber] | add // 0),
   seconds: ([$body | capture("(?<s>[0-9]+) s\\b") | .s | tonumber] | add // 0)};
def span: if length == 0 then 0 else (map(.t) | max) - (map(.t) | min) end;

($events | map(. + {t: (.at | epoch)})) as $ev
| (reduce $ev[] as $e ({}; if (($e.feature // "") != "") and ($e.issue != null or $e.pr != null)
    then (if $e.issue != null then .[$e.issue | tostring] = $e.feature else . end)
       | (if $e.pr != null then .[$e.pr | tostring] = $e.feature else . end)
    else . end)) as $fm0
| (reduce $ev[] as $e ($fm0; if $e.pr != null and $e.issue != null and .[$e.pr | tostring] == null and .[$e.issue | tostring] != null
    then .[$e.pr | tostring] = .[$e.issue | tostring] else . end)) as $fm
| ($ev | map(. + {feat:
    (if (.feature // "") != "" then .feature
     elif .issue != null then $fm[.issue | tostring]
     elif .pr != null then $fm[.pr | tostring]
     else null end)})) as $evf
| ($evf | map(select((.feature // "") != "")) | sort_by(.t)) as $named
| ($tokens[0] | map(. + {
    feature: (if .at == null then "(unknown)" else (.at | epoch) as $t | ([$named[] | select(.t <= $t)] | last | .feature) // "(planning)" end),
    day: (if .at == null then "(unknown)" else .at[0:10] end)})) as $tk
| ($comments | map(select(.unavailable != true) | . as $c | $c.comments | map(usage(.) + {feature: ($fm[$c.n | tostring] // "(unattributed)")}) | .[])) as $cm
| ($comments | map(select(.unavailable == true) | .n) | sort) as $missing
| ($evf | map(select(.feat != null))) as $fe
| (([$fe[] | .feat] + [$tk[] | .feature] + [$cm[] | .feature]) | unique | order) as $features
| def row($f):
    ([$fe[] | select(.feat == $f)]) as $e
    | ([$tk[] | select(.feature == $f) | .tokens] | add // 0) as $tokens
    | ([$cm[] | select(.feature == $f)]) as $c
    | {feature: $f,
       builds: ([$e[] | select(.tool == "po-approve" and .result == "ok")] | length),
       merged: ([$e[] | select(.tool == "outcome" and .result == "merged")] | length),
       failed: ([$e[] | select(.tool == "outcome" and .result == "failed")] | length),
       errors: ([$e[] | select(.tool == "outcome" and .result == "agent-error")] | length),
       wall: ($e | span),
       tokens: $tokens,
       turns: ([$c[].turns] | add // 0),
       seconds: ([$c[].seconds] | add // 0),
       cost: ([$c[].cost] | add // 0)};
  ([$features[] | row(.)]) as $rows
| ($ev | span) as $wall
| ([$ev[] | select(.tool != "run") | .tool] | unique) as $tools
| (($owners[0] // []) | map(select(.number != null)) | sort_by(.number)) as $no
| "# Factory loop report",
  "",
  (if ($ev | length) == 0 then "No events yet."
   else "Events from \($ev | map(.at) | min) to \($ev | map(.at) | max)." end),
  "",
  "## Per feature",
  "",
  "| Feature | Builds | Merged | Failed | Agent errors | Wall seconds | PO tokens | Factory turns | Factory seconds | Factory cost USD |",
  "|---|---|---|---|---|---|---|---|---|---|",
  ($rows[] | "| \(.feature) | \(.builds) | \(.merged) | \(.failed) | \(.errors) | \(.wall) | \(.tokens) | \(.turns) | \(.seconds) | \(.cost | r2) |"),
  "",
  "## Per tool",
  "",
  "| Tool | Calls | Seconds |",
  "|---|---|---|",
  ($tools[] | . as $t | [$ev[] | select(.tool == $t)] | "| \($t) | \(length) | \([.[] | .seconds // 0] | add) |"),
  "",
  "## Longest events",
  "",
  "| Tool | Result | Seconds | At | Feature | Issue | PR |",
  "|---|---|---|---|---|---|---|",
  ($evf | map(select(.tool != "run")) | sort_by([-(.seconds // 0), .at]) | .[:10][]
    | "| \(.tool) | \(.result) | \(.seconds // 0) | \(.at) | \(.feat // "-") | \(.issue // "-") | \(.pr // "-") |"),
  "",
  "## Needs-owner issues",
  "",
  "| Issue | Title | Opened | Open for seconds |",
  "|---|---|---|---|",
  ($no[] | "| #\(.number) | \((.title // "") | esc) | \(.created_at) | \(
      if .state == "closed" and (.closed_at | type) == "string" then ((.closed_at | epoch) - (.created_at | epoch)) | tostring
      else "still open" end) |"),
  "",
  "## Totals",
  "",
  "| | |",
  "|---|---|",
  "| Builds | \([$rows[].builds] | add // 0) |",
  "| Merged | \([$rows[].merged] | add // 0) |",
  "| Failed | \([$rows[].failed] | add // 0) |",
  "| Agent errors | \([$rows[].errors] | add // 0) |",
  "| Wall seconds | \($wall) |",
  "| PO tokens | \([$rows[].tokens] | add // 0) |",
  "| Factory turns | \([$rows[].turns] | add // 0) |",
  "| Factory seconds | \([$rows[].seconds] | add // 0) |",
  "| Factory cost USD | \([$rows[].cost] | add // 0 | r2) |",
  "| Needs-owner issues | \($no | length) |",
  "",
  "## PO tokens per day",
  "",
  "| Day | Tokens |",
  "|---|---|",
  ($tk | group_by(.day) | sort_by(if .[0].day == "(unknown)" then "~" else .[0].day end) | .[]
    | "| \(.[0].day) | \([.[].tokens] | add) |"),
  (if ($missing | length) > 0 or $owners_ok == false or $skipped > 0 then "", "## Notes", "" else empty end),
  (if $skipped > 0 then "- \($skipped) unreadable event lines skipped" else empty end),
  ($missing[] | "- comments unavailable for #\(.)"),
  (if $owners_ok == false then "- needs-owner issues unavailable" else empty end)
JQ
}

program="$(_count_defs)
$(report_program)"

jq -nr --slurpfile events "$events" --slurpfile tokens "$work/tokens.json" \
  --slurpfile comments "$work/comments.jsonl" --slurpfile owners "$work/owners.json" \
  --argjson owners_ok "$owners_ok" --argjson skipped "$skipped" "$program" > "$work/REPORT.md"

mkdir -p "$JOURNAL"
cp "$work/REPORT.md" "$JOURNAL/REPORT.md.tmp"
mv "$JOURNAL/REPORT.md.tmp" "$JOURNAL/REPORT.md"
