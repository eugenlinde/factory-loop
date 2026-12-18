#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

ALLOWED_IP='^(127\.[0-9]+\.[0-9]+\.[0-9]+|0\.0\.0\.0|192\.0\.2\.[0-9]+|198\.51\.100\.[0-9]+|203\.0\.113\.[0-9]+)$'
ALLOWED_EMAIL='(@users\.noreply\.github\.com|^noreply@anthropic\.com|\.invalid|@example\.(com|org|net)|\.test)$'

scan() {
  local patterns=$1 file found
  shift
  grep -v '^$' "$patterns" > "$WORK/patterns" || true
  for file in "$@"; do
    [ -f "$file" ] || continue
    grep -noE '(^|[^:0-9.])([0-9]{1,3}\.){3}[0-9]{1,3}([^0-9.]|$)' "$file" | sed -E 's/^([0-9]+):[^0-9]*([0-9.]+[0-9]).*$/\1:\2/' > "$WORK/found" || true
    while IFS= read -r found; do
      [[ ${found#*:} =~ $ALLOWED_IP ]] || printf '%s: address %s\n' "$file" "${found#*:}"
    done < "$WORK/found"
    grep -noE '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' "$file" > "$WORK/found" || true
    while IFS= read -r found; do
      [[ ${found#*:} =~ $ALLOWED_EMAIL ]] || printf '%s: email %s\n' "$file" "${found#*:}"
    done < "$WORK/found"
    if [ -s "$WORK/patterns" ]; then
      grep -niF -f "$WORK/patterns" "$file" > "$WORK/found" || true
      while IFS= read -r found; do
        printf '%s: private pattern at line %s\n' "$file" "${found%%:*}"
      done < "$WORK/found"
    fi
  done
}

echo "private.sh"

begin "an address outside loopback and the documentation ranges is caught"
bad_ip="10.1.2.$((1 + 2))"
printf 'server %s here\nok 127.0.0.1 and 203.0.113.5 and 0.0.0.0\nimage: alpine/socat:1.8.1.3\n' "$bad_ip" > "$CASE_DIR/a.txt"
OUTPUT=$(scan /dev/null "$CASE_DIR/a.txt")
expect_output "$CASE_DIR/a.txt: address $bad_ip"
end

begin "an email that is not a placeholder is caught"
bad_mail="a@b"".com"
printf '%s\n' "$bad_mail" x@users.noreply.github.com po@loop.invalid noreply@anthropic.com me@example.com > "$CASE_DIR/b.txt"
OUTPUT=$(scan /dev/null "$CASE_DIR/b.txt")
expect_output "$CASE_DIR/b.txt: email $bad_mail"
end

begin "a pattern from the private list is caught, case ignored"
printf 'Secret.Example\n\n' > "$CASE_DIR/patterns"
printf 'line one\nsee secret.example now\n' > "$CASE_DIR/c.txt"
OUTPUT=$(scan "$CASE_DIR/patterns" "$CASE_DIR/c.txt")
expect_output "$CASE_DIR/c.txt: private pattern at line 2"
end

begin "nothing personal in the repository"
files=()
git -C "$ROOT" ls-files -co --exclude-standard > "$WORK/files"
while IFS= read -r file; do
  files+=("$ROOT/$file")
done < "$WORK/files"
patterns=$ROOT/.private-patterns
[ -f "$patterns" ] || patterns=/dev/null
OUTPUT=$(scan "$patterns" "${files[@]}")
expect_output ""
end

finish
