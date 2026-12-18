#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

export TZ=UTC LOG_FOLLOW=cat

show() {
  begin "$1"
  export LOGS="$CASE_DIR/logs"
  mkdir -p "$LOGS"
  cat > "$LOGS/po-stream.jsonl"
  OUTPUT=$(PATH="$HERE/stubs:$PATH" bash "$ROOT/po/log.sh" 2>&1)
  STATUS=$?
}

echo "log.sh"

show "assistant text is printed as is" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"text","text":"Reading the roadmap."}]}}
JSON
expect_status 0
expect_output "Reading the roadmap."
end

show "a tool call is an arrow with the name and its arguments" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"po-read 7"}}]}}
JSON
expect_output '→ Bash({"command":"po-read 7"})'
end

show "tool arguments are cut at 200 characters" <<JSON
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"content":"$(printf 'x%.0s' {1..400})"}}]}}
JSON
expected="→ Write($(printf '{"content":"%s' "$(printf 'x%.0s' {1..400})" | cut -c1-200))"
expect_output "$expected"
end

show "a tool result shows its first 3 lines" <<'JSON'
{"type":"user","message":{"content":[{"type":"tool_result","content":"one\ntwo\nthree\nfour\nfive"}]}}
JSON
expect_output "← one
two
three"
end

show "a tool result given as text blocks is read too" <<'JSON'
{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"alpha\nbeta"}]}]}}
JSON
expect_output "← alpha
beta"
end

show "a rejected rate limit prints when it ends" <<'JSON'
{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":1796931000}}
JSON
expect_output "[limit until $(TZ=UTC jq -rn '1796931000 | strflocaltime("%H:%M")')]"
end

show "an allowed rate limit, system lines, results and broken lines print nothing" <<'JSON'
{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","resetsAt":1796931000}}
{"type":"system","subtype":"init"}
{"type":"result","subtype":"success","result":"ok"}
{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hmm"}]}}
{"type":"assis
not json at all
JSON
expect_status 0
expect_output ""
end

show "lines come out in order" <<'JSON'
{"type":"assistant","message":{"content":[{"type":"text","text":"first"},{"type":"tool_use","name":"po-read","input":{"issue":7}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","content":"body"}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"last"}]}}
JSON
expect_output "first
→ po-read({\"issue\":7})
← body
last"
end

show "odd content shapes do not stop the log" <<'JSON'
{"type":"assistant","message":{"content":"plain string"}}
{"type":"assistant","message":{"content":["text",7,null,{"type":"text","text":"kept"}]}}
{"type":"user","message":{"content":"plain string"}}
{"type":"user","message":{"content":[5,{"type":"tool_result","content":"fine"}]}}
{"type":"assistant","message":"flat"}
{"type":"assistant","message":{"content":[{"type":"text","text":"after"}]}}
JSON
expect_status 0
expect_output "kept
← fine
after"
end

begin "a malformed LOGS is refused"
OUTPUT=$(LOGS=relative bash "$ROOT/po/log.sh" 2>&1)
STATUS=$?
expect_status 2
end

finish
