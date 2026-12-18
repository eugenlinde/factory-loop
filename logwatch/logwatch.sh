#!/usr/bin/env bash
set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../bin/lib.sh"

loop_env_check FORGE_URL APP_REPO PO_TOKEN || exit 2

logs_dir=${LOGS:-}
state_dir=${STATE:-}
path_pattern='^/[A-Za-z0-9._/-]+$'
for path in "$logs_dir" "$state_dir"; do
  [[ $path =~ $path_pattern ]] || {
    echo "logwatch: LOGS or STATE is missing or not absolute" >&2
    exit 2
  }
done

hourly_limit=5
seen_file=$state_dir/logwatch-seen
hour_file=$state_dir/logwatch-hour
watch_log=$logs_dir/logwatch.log
mkdir -p "$logs_dir" "$state_dir"
touch "$seen_file"

if [ -n "${LOG_FOLLOW:-}" ]; then
  knob=$(loop_command LOG_FOLLOW) || exit 2
  follow=("$knob")
else
  follow=(tail -n 0 -F)
fi
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT

loop_forge || exit 1

note() {
  printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" >> "$watch_log"
}

fingerprint() {
  if command -v sha1sum > /dev/null 2>&1; then
    printf '%s' "$1" | sha1sum | cut -d' ' -f1
  else
    printf '%s' "$1" | shasum -a 1 | cut -d' ' -f1
  fi
}

clock_hour() {
  local now=${LOOP_NOW:-$(date +%s)}
  [[ $now =~ ^[0-9]{1,12}$ ]] || {
    echo "logwatch: LOOP_NOW is malformed" >&2
    return 2
  }
  jq -rn --argjson now "$now" '$now | strftime("%Y-%m-%dT%H")'
}

hour_count() {
  local hour=$1 stored_hour stored_count
  if [ -f "$hour_file" ] && read -r stored_hour stored_count < "$hour_file" &&
    [ "$stored_hour" = "$hour" ] && [[ $stored_count =~ ^[0-9]{1,6}$ ]]; then
    printf '%s\n' "$stored_count"
  else
    printf '0\n'
  fi
}

write_hour() {
  local temp=$state_dir/.logwatch-hour.$$
  if printf '%s %s\n' "$1" "$2" > "$temp" 2> /dev/null && mv "$temp" "$hour_file" 2> /dev/null; then
    return 0
  fi
  rm -f "$temp" 2> /dev/null
  return 1
}

IFS= read -r -d '' classify <<'JQ'
  def clean: gsub("[[:cntrl:]]"; " ");
  def neutral: gsub("@"; "@ ") | gsub("#(?<digit>[0-9])"; "# \(.digit)");
  def fence($text):
    (([$text | match("`+"; "g").length] | max // 0) + 1) as $longest
    | [$longest, 3] | max | . as $width | "`" * $width;
  def error_record($message; $line):
    ($message | clean) as $one_line
    | ($line | clean | .[:2000]) as $shown
    | [
        ("Error: " + ($one_line | .[:80] | neutral)),
        ($one_line | gsub("[0-9]+"; "N") | .[:200]),
        $shown,
        fence($shown)
      ] | join("\u001f");
  . as $line
  | (try {parsed: fromjson} catch {}) as $json
  | if ($json | has("parsed")) then
      $json.parsed
      | select(type == "object")
      | select((.level | tostring) as $level
          | ["error", "fatal", "50", "60"] | index($level))
      | (.msg // .err.message?) as $message
      | select(($message | type) == "string" and ($message | length) > 0)
      | error_record($message; $line)
    elif ($line | test("^[A-Za-z]*Error\\b")) then
      error_record($line; $line)
    else empty end
JQ

mem_hour=""
mem_count=0
mem_seen=""
mem_failed=""
mem_limited=""

report() {
  local record=$1 title normalised line fence hash hour number
  IFS=$'\037' read -r title normalised line fence <<< "$record"
  hash=$(fingerprint "$normalised")
  case $mem_seen in *"$hash"*) return 0 ;; esac
  grep -qxF "$hash" "$seen_file" && return 0
  hour=$(clock_hour) || exit 2
  if [ "$hour" != "$mem_hour" ]; then
    mem_hour=$hour
    mem_count=$(hour_count "$hour")
    mem_failed=""
    mem_limited=""
  fi
  case $mem_failed in *"$hash"*) return 0 ;; esac
  if [ "$mem_count" -ge "$hourly_limit" ]; then
    case $mem_limited in
      *"$hash"*) ;;
      *)
        mem_limited="$mem_limited $hash"
        note "limited $hash"
        ;;
    esac
    return 0
  fi
  mem_count=$((mem_count + 1))
  write_hour "$hour" "$mem_count" || note "state write failed: hour count"
  printf 'Source: logwatch\nFingerprint: %s\n\n%s\n%s\n%s\n' "$hash" "$fence" "$line" "$fence" > "$work/body"
  if number=$(forge_issue_create "$APP_REPO" "$title" "$work/body") && [[ $number =~ ^[1-9][0-9]{0,6}$ ]]; then
    mem_seen="$mem_seen $hash"
    printf '%s\n' "$hash" >> "$seen_file" 2> /dev/null || note "state write failed: seen $hash"
    note "opened $number $hash"
  else
    mem_failed="$mem_failed $hash"
    note "forge error $hash"
  fi
}

clock_hour > /dev/null || exit 2

"${follow[@]}" "$logs_dir/app.log" | jq -R -r --unbuffered "$classify" | while IFS= read -r record; do
  report "$record"
done
