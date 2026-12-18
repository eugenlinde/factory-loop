_count_defs() {
  cat <<'JQ'
def epoch:
  sub("\\.[0-9]+"; "") as $t
  | if $t | test("Z$") then $t | fromdateiso8601
    else
      ($t | capture("^(?<t>.{19})(?<s>[+-])(?<h>[0-9]{2}):(?<m>[0-9]{2})$")) as $z
      | (($z.t + "Z") | fromdateiso8601) - ((if $z.s == "+" then 1 else -1 end) * (($z.h | tonumber) * 3600 + ($z.m | tonumber) * 60))
    end;
def pending($issue):
  . as $events
  | ([range(0; length) | select($events[.].tool == "po-approve" and $events[.].result == "ok" and $events[.].issue == $issue)] | last) as $approved
  | $approved != null and ([range($approved + 1; length) | select($events[.].tool == "outcome" and $events[.].issue == $issue)] | length == 0);
def builds:
  . as $events
  | [range(0; length) as $i | $events[$i]
      | select(.tool == "po-approve" and .result == "ok")
      | . as $approval
      | ([range($i + 1; $events | length) | select($events[.].tool == "outcome" and $events[.].issue == $approval.issue)] | first) as $j
      | select($j == null
          or $events[$j].result != "agent-error"
          or any($events[$i + 1:$j][]; .tool == "po-approve" and .result == "ok" and .issue == $approval.issue))];
JQ
}

_count_failure_defs() {
  cat <<'JQ'
def agent_failure_sentences: [
  "**Spec agent:** stopped: the spec agent's run failed. Nothing on this issue was changed.",
  " did not run:** the reviewer could not be run, or the pull request could not be read (token, usage limit, time limit or the forge). The run's log names the reason.",
  " · CI green · review failed → needs human",
  ":** no change was written. The agent's run ended with an error (token, usage limit, time limit or the agent itself); the run's log has the reason.",
  "**Fix agent:** committed nothing. Its run ended with an error (token, usage limit, time limit or the agent itself); the run's log has the reason.",
  "**Fix agent:** committed a fix, but its run ended with an error after it, so the fix may be incomplete.",
  ":** pull request #N has a commit, but the agent's run ended with an error after it, so the work may be incomplete."
];
def agent_failure:
  gsub("#[0-9]+"; "#N") as $body
  | any(agent_failure_sentences[]; . as $sentence | $body | index($sentence) != null);
def latest_bot_body($bot; $since):
  [(.comments // [])[]
    | select(.author.login == $bot and (.createdAt | type) == "string" and (.createdAt | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T")))
    | (try (.createdAt | epoch) catch null) as $t
    | select($t != null and $t > $since)
    | {t: $t, body: (.body // "")}]
  | sort_by(.t) | last | .body // "";
JQ
}

_count_events() {
  local events=${JOURNAL:-/po/journal}/events.jsonl
  if [ -f "$events" ]; then
    cat "$events"
  fi
}

_count_last_closed() {
  local issues
  issues=$(forge_issues_labelled "$APP_REPO" needs-owner) || return 1
  jq -r --arg prefix "$1" "$(_count_defs)"'
    [.[] | select(.state == "closed" and (.closed_at | type) == "string" and ((.title // "") | startswith($prefix)))
      | .closed_at | epoch] | max // 0' <<< "$issues"
}

count_builds() {
  local feature=${1:-} since count
  loop_valid feature "$feature" || return 2
  since=$(_count_last_closed "[$feature]") || return 1
  count=$(_count_events | jq -s --arg feature "$feature" --argjson since "$since" "$(_count_defs)"'
    builds | map(select(.feature == $feature and (.at | epoch) > $since)) | length') || return 1
  printf '%s\n' "$count"
}

count_agent_error_streak() {
  local issue=${1:-} feature=${2:-} since count
  loop_valid issue "$issue" || return 2
  loop_valid feature "$feature" || return 2
  since=$(_count_last_closed "[$feature]") || return 1
  count=$(_count_events | jq -s --argjson issue "$issue" --argjson since "$since" "$(_count_defs)"'
    [.[] | select(.tool == "outcome" and .issue == $issue and (.at | epoch) > $since) | .result]
    | reduce .[] as $result (0; if $result == "agent-error" then . + 1 else 0 end)') || return 1
  printf '%s\n' "$count"
}

count_fail_streak() {
  local since count
  since=$(_count_last_closed "[ALL]") || return 1
  count=$(_count_events | jq -s --argjson since "$since" "$(_count_defs)"'
    [.[] | select(.tool == "outcome" and (.at | epoch) > $since)]
    | reduce .[] as $outcome (0; if $outcome.result == "merged" then 0 elif $outcome.result == "failed" then . + 1 else . end)') || return 1
  printf '%s\n' "$count"
}

count_total() {
  local count
  count=$(_count_events | jq -s "$(_count_defs)"' builds | length') || return 1
  printf '%s\n' "$count"
}

count_pending() {
  local issue=${1:-} pending
  loop_valid issue "$issue" || return 2
  pending=$(_count_events | jq -s --argjson issue "$issue" "$(_count_defs)"' pending($issue)') || return 1
  case $pending in
    true | false) printf '%s\n' "$pending" ;;
    *) return 1 ;;
  esac
}

count_open() {
  local count
  count=$(_count_events | jq -s "$(_count_defs)"'
    . as $events
    | [$events[] | select(.tool == "po-approve" and .result == "ok") | .issue] | unique
    | map(select(. as $issue | $events | pending($issue)))
    | length') || return 1
  printf '%s\n' "$count"
}

_count_approved_at() {
  local at
  at=$(_count_events | jq -rs --argjson issue "$1" "$(_count_defs)"'
    [.[] | select(.tool == "po-approve" and .result == "ok" and .issue == $issue)] | last
    | if . == null then 0 else .at | epoch end') || return 1
  [[ $at =~ ^[0-9]{1,12}$ ]] || return 1
  printf '%s\n' "$at"
}

count_agent_error() {
  local issue=${1:-} since found
  loop_valid issue "$issue" || return 2
  shift
  since=$(_count_approved_at "$issue") || return 2
  found=$(printf '%s\n' "$@" | jq -s --arg bot "$(forge_bot_name)" --argjson since "$since" "$(_count_defs)$(_count_failure_defs)"'
    any(.[]; latest_bot_body($bot; $since) | agent_failure)') || return 2
  case $found in
    true) return 0 ;;
    false) return 1 ;;
    *) return 2 ;;
  esac
}

loop_outcome() {
  local issue=${1:-} result=${2:-} why=${3-} feature pending extra
  loop_valid issue "$issue" || return 2
  case $result in
    merged | failed | agent-error) ;;
    *)
      echo "loop: not an outcome: $result" >&2
      return 2
      ;;
  esac
  loop_valid line "$why" || return 2
  feature=$(loop_feature_of_issue "$issue") || return
  pending=$(count_pending "$issue") || return 1
  [ "$pending" = true ] || return 0
  extra=$(jq -cn --argjson issue "$issue" --arg feature "$feature" --arg why "$why" '{issue: $issue, feature: $feature, why: $why}')
  loop_event outcome "$result" "$extra"
}
