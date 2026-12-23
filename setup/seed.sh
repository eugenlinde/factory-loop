#!/usr/bin/env bash
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
. "$ROOT/bin/lib.sh"

[ "$#" -eq 1 ] || {
  echo "usage: seed.sh VISION_FILE (a seed that stopped half way has to be repaired by hand)" >&2
  exit 2
}
vision=$1
[ -f "$vision" ] && [ -s "$vision" ] || {
  echo "seed: $vision is not a non-empty file" >&2
  exit 2
}

loop_env_check FORGE_URL APP_REPO PO_TOKEN CORE_URL STACK
[[ ${CORE_REF:-} =~ ^(v[0-9]+\.[0-9]+\.[0-9]+|[0-9a-f]{40})$ ]] || {
  echo "seed: CORE_REF must be a tag vX.Y.Z or a 40-character commit of the core" >&2
  exit 2
}
stack_name=${STACK:-}
core_url=${CORE_URL:-}
stack=$ROOT/stacks/$stack_name
template=$ROOT/template
[ -d "$stack/app" ] || {
  echo "seed: STACK $stack_name has no folder in stacks/" >&2
  exit 2
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export GIT_CONFIG_NOSYSTEM=1
remote=$FORGE_URL/$APP_REPO.git
branches=(main journal)

remote_git() {
  GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader GIT_CONFIG_VALUE_0="Authorization: token $PO_TOKEN" \
    git "$@"
}

redact() {
  sed "s|$PO_TOKEN|***|g"
}

if [ -n "${CORE:-}" ]; then
  core=$CORE
else
  core=$work/core
  env -u PO_TOKEN bash "$ROOT/images/fetch-core.sh" "$core" > /dev/null || {
    echo "seed: the core could not be fetched from $core_url at $CORE_REF" >&2
    exit 1
  }
fi
workflows=$core/example/.forgejo/workflows
[ -f "$core/factory/labels.sh" ] && [ -d "$workflows" ] || {
  echo "seed: $core is not the factory's core" >&2
  exit 1
}
for file in "$workflows"/factory-*.yml; do
  grep -q '^ *CORE_URL:' "$file" || {
    echo "seed: $(basename "$file") of the core at $CORE_REF cannot fetch the core from CORE_URL; use the core v0.5.0 or newer" >&2
    exit 2
  }
done

existing=$(remote_git ls-remote --heads "$remote" "${branches[@]/#/refs/heads/}" 2> "$work/ls-remote.err") || {
  echo "seed: cannot reach $APP_REPO" >&2
  redact < "$work/ls-remote.err" >&2
  exit 1
}
if [ -n "$existing" ]; then
  echo "seed: $APP_REPO already has a branch main or journal; nothing was written" >&2
  exit 3
fi

commit_all() {
  local dir=$1 branch=$2 message=$3
  git -C "$dir" -c core.hooksPath=/dev/null init -q -b "$branch"
  git -C "$dir" add -A
  git -C "$dir" -c core.hooksPath=/dev/null -c user.name=po -c user.email=po@loop.invalid commit -q -m "$message"
}

joined() {
  local first=$1 second=$2
  cat "$first"
  if [ -f "$second" ]; then
    echo
    cat "$second"
  fi
}

app=$work/app
mkdir -p "$app/app" "$app/.factory/prompts" "$app/.forgejo/workflows"
tar -C "$stack/app" --exclude=node_modules --exclude=dist -cf - . | tar -C "$app/app" -xf -
joined "$template/CLAUDE.md" "$stack/rules.md" > "$app/CLAUDE.md"
sed "s|^stacks=.*\$|stacks=$stack_name@app|" "$template/.factory/config" > "$app/.factory/config"
for file in "$template"/.factory/prompts/*.md; do
  name=$(basename "$file")
  joined "$file" "$stack/factory/prompts/$name" > "$app/.factory/prompts/$name"
done
for file in "$stack"/factory/*.sh; do
  cp -p "$file" "$app/.factory/$(basename "$file")"
done
cp "$stack/ci.yml" "$app/.forgejo/workflows/ci.yml"
for file in "$workflows"/factory-*.yml; do
  sed \
    -e "s|^\\( *CORE_URL: \\).*\$|\\1$core_url|" \
    -e "s|^\\( *CORE_REF: \\).*\$|\\1$CORE_REF|" \
    "$file" > "$app/.forgejo/workflows/$(basename "$file")"
done
cp "$vision" "$app/VISION.md"
commit_all "$app" main "Seed the app from the $stack_name stack"

journal=$work/journal
mkdir -p "$journal/decisions" "$journal/qa"
cp "$vision" "$journal/VISION.md"
printf '# Roadmap\n## Journeys\n## Features\n| Id | Title | Status | Issues |\n' > "$journal/ROADMAP.md"
: > "$journal/decisions/.gitkeep"
: > "$journal/qa/.gitkeep"
printf 'qa/shots/*.yml\nqa/shots/.playwright-mcp/\n' > "$journal/.gitignore"
commit_all "$journal" journal "Seed the journal"

git -C "$app" fetch -q "$journal" journal:journal
remote_git -C "$app" -c core.hooksPath=/dev/null push -q --atomic "$remote" "${branches[@]}" > /dev/null 2> "$work/push.err" || {
  echo "seed: pushing $APP_REPO failed" >&2
  redact < "$work/push.err" >&2
  exit 1
}

FACTORY_TOKEN=$PO_TOKEN GITHUB_SERVER_URL=$FORGE_URL bash "$core/factory/labels.sh" --repo "$APP_REPO" || {
  echo "seed: creating the labels of $APP_REPO failed" >&2
  exit 1
}

(
  CORE=$core
  loop_forge host
  forge_label_ensure "$APP_REPO" needs-owner d93f0b "The PO needs the owner's answer"
) || {
  echo "seed: creating the label needs-owner on $APP_REPO failed" >&2
  exit 1
}

echo "seeded $APP_REPO: main and journal, core $CORE_REF from $core_url"
