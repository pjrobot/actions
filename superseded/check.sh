#!/usr/bin/env bash
# Say whether the commit under test has been replaced on the remote, so the jobs after this
# one can be skipped. Writes superseded=true|false to GITHUB_OUTPUT.
#
# For a pull request it asks the remote for refs/pull/<n>/head (Forgejo and GitHub both
# publish it). For a push to a branch, only when PUSH is "true", it asks for refs/heads/<name>.
#
# Inputs, as environment variables:
#   PULL_NUMBER  the pull request's number; empty outside a pull request
#   TESTED_SHA   the commit this run tests
#   REMOTE       the remote to ask (default origin); run from a checkout
#   PUSH         "true" to check a push run against its branch; default "false"
#   REF          the ref the push run is for, refs/heads/<name>; only read when PUSH is "true"
#
# Any doubt is "false", so the caller runs everything: no pull request (and PUSH off), a failed
# lookup, a ref the remote doesn't have, or an input that doesn't look right. Only a head that
# is positively a different commit is "true".
set -euo pipefail
shopt -s inherit_errexit

pull="${PULL_NUMBER:-}"
tested="${TESTED_SHA:-}"
remote="${REMOTE:-origin}"
push="${PUSH:-false}"
ref="${REF:-}"
out="${GITHUB_OUTPUT:-/dev/null}"

answer() {
  echo "superseded=$1" >> "$out"
  echo "$2"
}

# head_of <ref> <what>: answers from the remote's commit for <ref>, compared with $tested.
# <what> names the ref in the messages ("Pull request #7", "Branch main").
head_of() {
  local want="$1" what="$2" listing current
  if ! listing="$(git ls-remote "$remote" "$want" 2>/dev/null)"; then
    answer false "::warning::couldn't ask $remote for $want; running everything."
    return
  fi
  # ls-remote matches a pattern against the end of each ref, so keep the exact ref only.
  current="$(awk -v want="$want" '$2 == want { print $1 }' <<<"$listing")"
  if [ -z "$current" ]; then
    answer false "::warning::$remote has no $want; running everything."
    return
  fi
  if [ "$current" != "$tested" ]; then
    answer true "$what has moved on from $tested to $current; its newer run covers it."
  else
    answer false "$what is still at $tested."
  fi
}

sha_ok() { [[ "$tested" =~ ^[0-9a-f]{40}([0-9a-f]{24})?$ ]]; }

if [ -n "$pull" ]; then
  if [[ ! "$pull" =~ ^[0-9]+$ ]] || ! sha_ok; then
    answer false "::warning::pull-number '$pull' or tested-sha '$tested' doesn't look right; running everything."
    exit 0
  fi
  head_of "refs/pull/$pull/head" "Pull request #$pull"
  exit 0
fi

case "$push" in
  true) ;;
  false)
    answer false "Not a pull request run, and push is off; nothing to compare."
    exit 0
    ;;
  *)
    answer false "::warning::push '$push' isn't \"true\" or \"false\"; running everything."
    exit 0
    ;;
esac

if [[ "$ref" != refs/heads/* ]]; then
  answer false "Not a run for a branch ('$ref'); nothing to compare."
  exit 0
fi
if ! git check-ref-format "$ref" || ! sha_ok; then
  answer false "::warning::ref '$ref' or tested-sha '$tested' doesn't look right; running everything."
  exit 0
fi
head_of "$ref" "Branch ${ref#refs/heads/}"
