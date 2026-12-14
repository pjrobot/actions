#!/usr/bin/env bash
# Tests for superseded/check.sh, against a throwaway remote that publishes refs/pull/<n>/head
# and a branch.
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

# A remote with pull request 7 and main both at the second commit, a branch whose name ends in
# another pull request's ref (ls-remote matches patterns by suffix), and a checkout to run from.
git init -q "$tmp/work"
git -C "$tmp/work" commit -q --allow-empty -m one
first="$(git -C "$tmp/work" rev-parse HEAD)"
git -C "$tmp/work" commit -q --allow-empty -m two
second="$(git -C "$tmp/work" rev-parse HEAD)"
git init -q --bare "$tmp/remote.git"
git -C "$tmp/work" push -q "$tmp/remote.git" "HEAD:refs/pull/7/head" HEAD:main \
  "$first:refs/pull/8/head" "$second:refs/heads/x/refs/pull/8/head"
git -C "$tmp/work" remote add origin "$tmp/remote.git"

# run <name> PULL_NUMBER TESTED_SHA [REMOTE]: leaves its output in $out and its answer in $got.
# PUSH and REF are passed through from the caller's environment, unset unless a test sets them.
run() {
  local gh="$tmp/$1.out"
  : > "$gh"
  out="$(cd "$tmp/work" && PULL_NUMBER="$2" TESTED_SHA="$3" REMOTE="${4:-origin}" GITHUB_OUTPUT="$gh" bash "$check" 2>&1)"
  got="$(sed -n 's/^superseded=//p' "$gh")"
}

# push_run <name> TESTED_SHA REF [PUSH]: a run outside a pull request, with push on by default.
push_run() {
  PUSH="${4:-true}" REF="$3" run "$1" "" "$2"
}

run head 7 "$second"
if [ "$got" = false ] && grep -q "still at $second" <<<"$out"; then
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

run suffix 8 "$first"
if [ "$got" = false ] && grep -q "still at $first" <<<"$out"; then
  pass "a branch whose name ends in a pull request's ref doesn't count as its head"
else
  fail "a branch whose name ends in a pull request's ref doesn't count as its head: $got / $out"
fi

push_run push-off "$first" refs/heads/main false
if [ "$got" = false ] && grep -q "push is off" <<<"$out"; then
  pass "with push off, an older commit on a branch runs everything"
else
  fail "with push off, an older commit on a branch runs everything: $got / $out"
fi

push_run push-head "$second" refs/heads/main
if [ "$got" = false ] && grep -q "Branch main is still at $second" <<<"$out"; then
  pass "a push of the branch's head is not superseded"
else
  fail "a push of the branch's head is not superseded: $got / $out"
fi

push_run push-older "$first" refs/heads/main
if [ "$got" = true ] && grep -q "Branch main has moved on from $first to $second" <<<"$out"; then
  pass "a push the branch has moved on from is superseded, and the step says by what"
else
  fail "a push the branch has moved on from is superseded, and the step says by what: $got / $out"
fi

push_run push-tag "$first" refs/tags/v1
if [ "$got" = false ] && grep -q "Not a run for a branch" <<<"$out"; then
  pass "a tag push runs everything"
else
  fail "a tag push runs everything: $got / $out"
fi

push_run push-gone "$first" refs/heads/gone
if [ "$got" = false ] && grep -q "has no refs/heads/gone" <<<"$out"; then
  pass "a branch the remote doesn't have runs everything"
else
  fail "a branch the remote doesn't have runs everything: $got / $out"
fi

push_run push-bad-ref "$first" "refs/heads/a..b"
if [ "$got" = false ] && grep -q "doesn't look right" <<<"$out"; then
  pass "a malformed branch name runs everything"
else
  fail "a malformed branch name runs everything: $got / $out"
fi

push_run push-bad-sha "nope" refs/heads/main
if [ "$got" = false ] && grep -q "doesn't look right" <<<"$out"; then
  pass "a malformed commit on a push runs everything"
else
  fail "a malformed commit on a push runs everything: $got / $out"
fi

push_run push-bad-flag "$first" refs/heads/main yes
if [ "$got" = false ] && grep -q "isn't \"true\" or \"false\"" <<<"$out"; then
  pass "a push value other than true or false runs everything"
else
  fail "a push value other than true or false runs everything: $got / $out"
fi

PUSH=true REF=refs/heads/main run push-with-pr 7 "$first"
if [ "$got" = true ] && grep -q "Pull request #7" <<<"$out"; then
  pass "with push on, a pull request run still checks the pull request"
else
  fail "with push on, a pull request run still checks the pull request: $got / $out"
fi

run no-ref 99 "$first"
if [ "$got" = false ] && grep -q "has no refs/pull/99/head" <<<"$out"; then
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
