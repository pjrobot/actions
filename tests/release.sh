#!/usr/bin/env bash
# Tests for release/release.sh, run against throwaway repositories with a bare remote.
#
#   bash tests/release.sh
#
# Needs only git.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
release="$here/../release/release.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

# A repository with a bare remote, a shipped file under lib/, a test under tests/, and VERSION
# 0.1.0 with its changelog entry.
new_repo() {
  local dir="$tmp/$1"
  git init -q --bare -b main "$tmp/$1.git"
  git init -q -b main "$dir"
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" config user.name test
  git -C "$dir" config commit.gpgsign false
  git -C "$dir" config tag.gpgsign false
  git -C "$dir" remote add origin "$tmp/$1.git"
  mkdir -p "$dir/lib" "$dir/tests"
  echo one > "$dir/lib/thing.sh"
  echo test > "$dir/tests/thing.sh"
  echo 0.1.0 > "$dir/VERSION"
  printf '# Changelog\n\n## 0.1.0\n\n- First.\n' > "$dir/CHANGELOG.md"
  commit "$dir" "first"
  git -C "$dir" push -q origin main
  echo "$dir"
}

commit() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }

bump() {
  echo "$2" > "$1/VERSION"
  printf '# Changelog\n\n## %s\n\n- Next.\n' "$2" > "$1/CHANGELOG.md"
}

# run DIR MODE LOG [VAR=value...]: run the script in DIR, with lib/ as the shipped path unless
# a RELEASE_SHIPPED pair overrides it. Outputs land in $tmp/out.
run() {
  local dir="$1" mode="$2" log="$3"
  shift 3
  : > "$tmp/out"
  (cd "$dir" && env GITHUB_OUTPUT="$tmp/out" RELEASE_SHIPPED=$'lib\n' "$@" bash "$release" "$mode") > "$log" 2>&1
}

# expect_ok NAME LOG PATTERN DIR MODE [VAR=value...]: the run passes and logs PATTERN.
expect_ok() {
  local name="$1" log="$2" pattern="$3"
  shift 3
  if run "$1" "$2" "$log" "${@:3}" && grep -q "$pattern" "$log"; then pass "$name"; else fail "$name"; cat "$log"; fi
}

# expect_fail NAME LOG PATTERN DIR MODE [VAR=value...]: the run fails and logs PATTERN.
expect_fail() {
  local name="$1" log="$2" pattern="$3"
  shift 3
  if run "$1" "$2" "$log" "${@:3}"; then fail "$name (it passed)"; cat "$log"
  elif grep -q "$pattern" "$log"; then pass "$name"
  else fail "$name, naming the reason"; cat "$log"; fi
}

n=0
# check_ok / check_fails DIR NAME PATTERN [VAR=value...]
check_ok() { n=$((n + 1)); expect_ok "$2" "$tmp/check$n.log" "$3" "$1" check "${@:4}"; }
check_fails() { n=$((n + 1)); expect_fail "$2" "$tmp/check$n.log" "$3" "$1" check "${@:4}"; }

# 1. A first version with a changelog entry would be released.
repo="$(new_repo first)"
check_ok "$repo" "a first version would be tagged" "A merge tags v0.1.0 (latest release: none)"
if grep -qx "release=true" "$tmp/out" && grep -qx "tag=v0.1.0" "$tmp/out" && grep -qx "version=0.1.0" "$tmp/out"; then
  pass "check writes its outputs"
else
  fail "check writes its outputs"; cat "$tmp/out"
fi

# 2. tag pushes the tag once, and a second run does nothing.
expect_ok "tag pushes a new tag" "$tmp/tag1.log" "Released v0.1.0" "$repo" tag
if git -C "$tmp/first.git" rev-parse -q --verify refs/tags/v0.1.0 > /dev/null; then
  pass "the tag reaches the remote"
else
  fail "the tag reaches the remote"
fi
expect_ok "tag again does nothing" "$tmp/tag2.log" "v0.1.0 exists; nothing to release" "$repo" tag
if grep -qx "release=false" "$tmp/out"; then
  pass "a repeat tag reports release=false"
else
  fail "a repeat tag reports release=false"
fi

# 3. A change outside the shipped paths needs no bump.
echo more >> "$repo/tests/thing.sh"
commit "$repo" "test only"
check_ok "$repo" "an unshipped change releases nothing" "A merge releases nothing"

# 4. A shipped change without a bump fails.
echo two >> "$repo/lib/thing.sh"
commit "$repo" "change lib"
check_fails "$repo" "a shipped change without a bump fails" "Shipped files changed since v0.1.0"

# 5. ...unless the change is excluded by a pathspec.
check_ok "$repo" "an excluded path needs no bump" "A merge releases nothing" \
  RELEASE_SHIPPED=$'.\n:(exclude)lib\n:(exclude)tests\n'

# 6. A bump without a changelog entry fails; with one, it would be released.
echo 0.2.0 > "$repo/VERSION"
commit "$repo" "bump only"
check_fails "$repo" "a bump without a changelog entry fails" "has no '## 0.2.0' entry"
bump "$repo" 0.2.0
commit "$repo" "changelog"
check_ok "$repo" "a bump with a changelog entry would be tagged" "A merge tags v0.2.0 (latest release: v0.1.0)"

# 7. A version lower than the latest release fails.
git -C "$repo" tag v0.3.0
check_fails "$repo" "a version below the latest release fails" "lower than the latest release, v0.3.0"
git -C "$repo" tag -d v0.3.0 > /dev/null

# 8. A heading for a longer version does not count as this one's entry.
bump "$repo" 0.2.1
sed -i 's/^## 0.2.1$/## 0.2.10/' "$repo/CHANGELOG.md"
commit "$repo" "near-miss heading"
check_fails "$repo" "a near-miss changelog heading is refused" "has no '## 0.2.1' entry"

# 9. A tag prefix keeps packages apart: pkg-v releases ignore v releases.
pkg="$(new_repo prefixed)"
git -C "$pkg" tag v9.0.0
check_ok "$pkg" "a prefix ignores other prefixes' tags" "A merge tags pkg-v0.1.0 (latest release: none)" \
  RELEASE_TAG_PREFIX=pkg-v

# 10. A malformed version, a missing version file and an unknown mode are refused.
echo "1.2" > "$pkg/VERSION"
commit "$pkg" "bad version"
check_fails "$pkg" "a malformed version is refused" "not a version like 1.2.3"
check_fails "$pkg" "a missing version file is refused" "does not exist" RELEASE_VERSION_FILE=nope
expect_fail "an unknown mode is refused" "$tmp/mode.log" "not check or tag" "$pkg" publish

# 11. A shallow clone is refused.
git clone -q --depth 1 "file://$tmp/first.git" "$tmp/shallow"
check_fails "$tmp/shallow" "a shallow clone is refused" "shallow clone"

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
