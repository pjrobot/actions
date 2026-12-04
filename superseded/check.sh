#!/usr/bin/env bash
# Say whether a pull request's head has moved on from the commit under test, by asking the
# remote for refs/pull/<n>/head (Forgejo and GitHub both publish it). Writes
# superseded=true|false to GITHUB_OUTPUT.
#
# Inputs, as environment variables:
#   PULL_NUMBER  the pull request's number; empty outside a pull request
#   TESTED_SHA   the commit this run tests
#   REMOTE       the remote to ask (default origin); run from a checkout
#
# Any doubt is "false", so the caller runs everything: no pull request, a failed lookup, or a
# ref the remote doesn't have. Only a head that is positively a different commit is "true".
set -euo pipefail
shopt -s inherit_errexit

pull="${PULL_NUMBER:-}"
tested="${TESTED_SHA:-}"
remote="${REMOTE:-origin}"
out="${GITHUB_OUTPUT:-/dev/null}"

answer() {
  echo "superseded=$1" >> "$out"
  echo "$2"
}

if [ -z "$pull" ] || [ -z "$tested" ]; then
  answer false "Not a pull request run; nothing to compare."
  exit 0
fi
if [[ ! "$pull" =~ ^[0-9]+$ ]] || [[ ! "$tested" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; then
  answer false "::warning::pull-number '$pull' or tested-sha '$tested' doesn't look right; running everything."
  exit 0
fi

if ! current="$(git ls-remote "$remote" "refs/pull/$pull/head" 2>/dev/null | cut -f1)"; then
  answer false "::warning::couldn't ask $remote for pull request #$pull's head; running everything."
  exit 0
fi
if [ -z "$current" ]; then
  answer false "::warning::$remote has no head for pull request #$pull; running everything."
  exit 0
fi

if [ "$current" != "$tested" ]; then
  answer true "Pull request #$pull has moved on from $tested to $current; its newer run covers it."
else
  answer false "Pull request #$pull's head is still $tested."
fi
