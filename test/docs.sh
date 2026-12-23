#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

README=$ROOT/README.md
GUIDE=$ROOT/CLAUDE.md
VISION=$ROOT/VISION.example.md

echo "docs.sh"

begin "every setting in .env.example is named in the README and known to lib.sh"
names=$(sed -n 's/^\([A-Z_][A-Z0-9_]*\)=.*/\1/p' "$ROOT/.env.example")
[ -n "$names" ] || fail ".env.example has no settings"
for name in $names; do
  grep -qF "\`$name\`" "$README" || fail "the README does not name $name"
  bash -c '. "$1" && _loop_kind_of_variable "$2"' - "$ROOT/bin/lib.sh" "$name" > /dev/null || fail "lib.sh does not know $name"
done
end

begin "every repository path the README and CLAUDE.md name exists or is a file git ignores"
tick='`'
grep -ohE "${tick}[^${tick} ]+${tick}" "$README" "$GUIDE" | tr -d "$tick" | sort -u > "$WORK/paths"
grep -E '^(bin|po|stacks|setup|template|app-config|images|deployer|logwatch|egress|report|test)/[A-Za-z0-9._/-]*$|^(\.env\.example|compose\.yml|VISION\.example\.md|LICENSE)$' "$WORK/paths" > "$WORK/repo-paths"
[ "$(wc -l < "$WORK/repo-paths" | tr -d ' ')" -ge 10 ] || fail "fewer than 10 repository paths found"
while IFS= read -r path; do
  [ -e "$ROOT/$path" ] || git -C "$ROOT" check-ignore -q "$path" || fail "no such path: $path"
done < "$WORK/repo-paths"
end

begin "the README and CLAUDE.md name nothing that left with the experiment"
if grep -nE "po-mcp|factory-core|CORE_REPO|OPENROUTER|LLM_MODEL|(^|[^a-z_])evals?([^a-z_]|'s|\$)|gold set|Statistik|stat\\.ee|mcp-inspector|ticket\\.md" "$README" "$GUIDE" "$VISION"; then fail "found one"; fi
end

begin "the README has its sections in order"
expected='## What it is
## What it did
## How it runs
## The app contract
## Setup
## Dry-run checks
## Watch
## STOP
## Resume
## Numbers
## Limits
## Adding a stack
## Tests
## License'
OUTPUT=$(grep -E '^## ' "$README")
expect_output "$expected"
end

begin "the README tells a newcomer to start from the vision example and the seed"
for text in 'cp VISION.example.md VISION.md' 'bash setup/seed.sh VISION.md' 'docker compose build' 'docker compose up -d' 'claude setup-token' 'https://github.com/eugenlinde/factory'; do
  grep -qF -- "$text" "$README" || fail "the README lacks: $text"
done
end

begin "the README says one loop runs per machine and how to retire one"
for text in 'One copy runs per machine' 'docker compose -p loop-app down -v' 'docker compose down -v' "\`none\`"; do
  grep -qF -- "$text" "$README" || fail "the README lacks: $text"
done
if grep -qF 'clone it again' "$README"; then fail "the README still says to clone it again"; fi
grep -qF 'EGRESS_HOSTS' "$VISION" || fail "VISION.example.md does not point to EGRESS_HOSTS"
end

begin "the README says what the first run did"
section=$(awk '/^## What it did$/ { on = 1; next } /^## / { on = 0 } on' "$README")
for text in '44 hours' '40' '35 merged' '33' '2'; do
  grep -qF -- "$text" <<< "$section" || fail "What it did lacks: $text"
done
end

begin ".env.example shows that EGRESS_HOSTS takes several hosts"
grep -qE '^EGRESS_HOSTS=[a-z0-9.-]+,[a-z0-9.-]+$' "$ROOT/.env.example" || fail "the EGRESS_HOSTS placeholder shows one host"
end

begin "VISION.example.md has the headings the PO reads"
for heading in '## What' '## For whom' '## Language' '## Outside services' '## Done means' '## Open questions'; do
  grep -qx -- "$heading" "$VISION" || fail "VISION.example.md lacks: $heading"
done
grep -qF '"## Done means"' "$ROOT/po/START.md" || fail "START.md does not read Done means"
grep -qF '"## Open questions"' "$ROOT/po/START.md" || fail "START.md does not read Open questions"
end

begin "CLAUDE.md says how to test and what must stay private"
for text in 'bash test/run-all.sh' 'bash test/stack-app.sh' '.private-patterns' 'set -euo pipefail' 'shellcheck'; do
  grep -qF -- "$text" "$GUIDE" || fail "CLAUDE.md lacks: $text"
done
end

begin "GitHub CI runs the tests with the core at the pinned CORE_REF"
workflow=$ROOT/.github/workflows/test.yml
[ -f "$workflow" ] || fail "no .github/workflows/test.yml"
for text in 'repository: eugenlinde/factory' 'path: .core' "s/^CORE_REF=//p' .env.example" "CORE=\$PWD/.core bash test/run-all.sh" 'bash test/stack-app.sh' 'shellcheck'; do
  grep -qF -- "$text" "$workflow" || fail "test.yml lacks: $text"
done
if ! grep -qx 'permissions:' "$workflow" || ! grep -qx '  contents: read' "$workflow"; then fail "the workflow token is not read-only"; fi
[ "$(grep -c 'uses: actions/checkout' "$workflow")" = "$(grep -c 'persist-credentials: false' "$workflow")" ] || fail "a checkout keeps the token in .git/config"
end

finish
