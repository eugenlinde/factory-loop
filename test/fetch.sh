#!/usr/bin/env bash
set -uo pipefail

. "$(dirname "$0")/harness.sh"

fetch() {
  OUTPUT=$(env -i PATH="$HERE/stubs:$PATH" STUB_LOG="$STUB_LOG" CORE_DIR="$CASE_DIR/core" "$@" bash "$HERE/fetch-core.sh" 2>&1)
  STATUS=$?
}

GOOD=(CORE_URL=https://github.example/ownerone/factory CORE_REF=v1.2.3)

echo "fetch-core"

begin "CORE set skips the clone"
fetch CORE=/somewhere "${GOOD[@]}"
expect_status 0
expect_log_exactly ""
end

begin "a CORE_URL that is not https exits 2 before any clone"
fetch CORE_REF=v1 CORE_URL=http://x.test/o/factory
expect_status 2
expect_output_has CORE_URL
expect_log_exactly ""
end

begin "a malformed CORE_REF exits 2 before any clone"
fetch CORE_URL=https://x.test/o/factory CORE_REF=--upload-pack=x
expect_status 2
expect_output_has CORE_REF
expect_log_exactly ""
end

begin "a tag is cloned from CORE_URL"
fetch "${GOOD[@]}"
expect_status 0
expect_log_exactly "git clone --quiet --depth 1 --branch v1.2.3 https://github.example/ownerone/factory $CASE_DIR/core"
end

begin "a CORE_DIR that is not an absolute path exits 2 before anything is removed"
for value in relative/core '/x;rm' '/a/../b'; do
  fetch "${GOOD[@]}" "CORE_DIR=$value"
  expect_status 2
  expect_output_has CORE_DIR
  expect_log_exactly ""
done
end

begin "the core goes into CORE_DIR, and the default is the repository's .core"
mkdir -p "$CASE_DIR/core"
touch "$CASE_DIR/core/old"
fetch "${GOOD[@]}"
[ ! -e "$CASE_DIR/core/old" ] || fail "the old core was kept"
grep -qF "target=\${CORE_DIR:-\$ROOT/.core}" "$HERE/fetch-core.sh" || fail "the default is not .core"
end

begin "a hidden folder such as .core is a valid CORE_DIR"
fetch "${GOOD[@]}" "CORE_DIR=$CASE_DIR/.core"
expect_status 0
expect_log_exactly "git clone --quiet --depth 1 --branch v1.2.3 https://github.example/ownerone/factory $CASE_DIR/.core"
end

begin "a 40-character commit is fetched by its sha into a new repository and checked out"
SHA=0123456789abcdef0123456789abcdef01234567
fetch CORE_URL=https://github.example/ownerone/factory CORE_REF=$SHA
expect_status 0
expect_log_exactly "git init -q $CASE_DIR/core" \
  "git -C $CASE_DIR/core fetch -q --depth 1 https://github.example/ownerone/factory $SHA" \
  "git -C $CASE_DIR/core checkout -q FETCH_HEAD"
end

finish
