#!/usr/bin/env bash
# Tests for superseded/check.sh, against a throwaway remote that publishes refs/pull/<n>/head.
#
#   bash tests/superseded.sh
#
# Needs git. No network.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
check="$here/../superseded/check.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

git() { command git -c user.name=test -c user.email=test@example.test -c init.defaultBranch=main "$@"; }

# A remote with pull request 7 at its second commit, and a checkout of it to run from.
git init -q "$tmp/work"
git -C "$tmp/work" commit -q --allow-empty -m one
first="$(git -C "$tmp/work" rev-parse HEAD)"
git -C "$tmp/work" commit -q --allow-empty -m two
second="$(git -C "$tmp/work" rev-parse HEAD)"
git init -q --bare "$tmp/remote.git"
git -C "$tmp/work" push -q "$tmp/remote.git" "HEAD:refs/pull/7/head" HEAD:main
git -C "$tmp/work" remote add origin "$tmp/remote.git"

# run <name> PULL_NUMBER TESTED_SHA [REMOTE]: leaves its output in $out and its answer in $got.
run() {
  local gh="$tmp/$1.out"
  : > "$gh"
  out="$(cd "$tmp/work" && PULL_NUMBER="$2" TESTED_SHA="$3" REMOTE="${4:-origin}" GITHUB_OUTPUT="$gh" bash "$check" 2>&1)"
  got="$(sed -n 's/^superseded=//p' "$gh")"
}

run head 7 "$second"
if [ "$got" = false ] && grep -q "still $second" <<<"$out"; then
  pass "the pull request's head is not superseded"
else
  fail "the pull request's head is not superseded: $got / $out"
fi

run older 7 "$first"
if [ "$got" = true ] && grep -q "moved on from $first to $second" <<<"$out"; then
  pass "an older commit is superseded, and the step says by what"
else
  fail "an older commit is superseded, and the step says by what: $got / $out"
fi

run push "" ""
if [ "$got" = false ]; then pass "outside a pull request, it isn't"; else fail "outside a pull request, it isn't: $got"; fi

run no-ref 99 "$first"
if [ "$got" = false ] && grep -q "has no head" <<<"$out"; then
  pass "a pull request the remote doesn't know runs everything"
else
  fail "a pull request the remote doesn't know runs everything: $got / $out"
fi

run bad-remote 7 "$first" "$tmp/no-such-remote.git"
if [ "$got" = false ] && grep -q "couldn't ask" <<<"$out"; then
  pass "a remote that can't be read runs everything"
else
  fail "a remote that can't be read runs everything: $got / $out"
fi

run bad-input "7; rm -rf /" "$first"
if [ "$got" = false ] && grep -q "doesn't look right" <<<"$out"; then
  pass "a malformed pull number runs everything"
else
  fail "a malformed pull number runs everything: $got / $out"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
