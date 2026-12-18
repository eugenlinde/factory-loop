#!/bin/bash -p
set -uo pipefail

LC_ALL=C

refuse() {
  printf '%s\n' "$1"
  exit 2
}

check() {
  local command head rest body tool known nl sq dq bare argument pattern
  tools=(po-approve po-ask-owner po-close po-deployed po-done po-issue-close po-issue-comment po-issue-open po-journal-save po-merge po-read po-wait)
  [ -x /usr/bin/jq ] || refuse "jq is missing; every command is refused"
  command=$(HOME=/nonexistent /usr/bin/jq -sj '
    if length == 1 and (.[0] | type) == "object" and (.[0].tool_input | type) == "object" and (.[0].tool_input.command | type) == "string"
    then .[0].tool_input.command | if explode | any(. == 0) then error("nul") else . + "." end
    else error("no command") end' 2> /dev/null) || refuse "the hook input is not a Bash call with a command"
  command=${command%.}
  command=${command%$'\n'}

  nl=$'\n'
  sq="'[^'$nl]*'"
  dq="\"[^\"\$\`\\$nl]*\""
  bare='[A-Za-z0-9_./:=@%+,-]+'
  argument="($sq|$dq|$bare)"

  if [[ $command == *"$nl"* ]]; then
    head=${command%%"$nl"*}
    rest=${command#*"$nl"}
    [[ $head == *" <<'EOF'" ]] || refuse "a line break is allowed only in the body of a heredoc <<'EOF'"
    [[ $rest == *"${nl}EOF" ]] || refuse "the heredoc must end with a line EOF and nothing after it"
    body=${rest%"${nl}EOF"}
    [[ $nl$body$nl != *"${nl}EOF${nl}"* ]] || refuse "the heredoc body has a line EOF before its end"
    head=${head%" <<'EOF'"}
    pattern="^(po-[a-z]+(-[a-z]+)*)(( $argument)*)\$"
  else
    head=$command
    pattern="^(po-[a-z]+(-[a-z]+)*)(( $argument)*)( <<< ($sq|$dq))?\$"
  fi

  [[ $head =~ $pattern ]] || refuse "only a po-* tool with quoted or plain arguments may run: no variables, no other command, no ; & | \$( \` > < ( )"
  tool=${BASH_REMATCH[1]}
  for known in "${tools[@]}"; do
    [ "$known" != "$tool" ] || exit 0
  done
  refuse "$tool is not one of the po-* tools"
}

reason=$(check 2> /dev/null)
status=$?
if [ "$status" -eq 0 ] && [ -z "$reason" ]; then
  exit 0
fi
[ -n "$reason" ] || reason="internal error; refused"
printf 'bash-guard: %s\n' "${reason%%$'\n'*}" >&2
exit 2
