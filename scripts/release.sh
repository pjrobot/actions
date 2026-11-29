#!/usr/bin/env bash
# The version in VERSION is the release. This script checks a change against that rule, and
# tags the release on main.
#
#   scripts/release.sh check   on every PR and push: say what a merge would release, and
#                              fail if shipped files changed without a version bump
#   scripts/release.sh tag     on main: tag v<VERSION> if that tag does not exist yet
#
# "Shipped" means every directory holding an action.yml. Tests, docs and CI change nothing a
# consumer gets, so they need no bump. Needs the full history and tags (fetch-depth: 0).
set -euo pipefail

mode="${1:?usage: release.sh check|tag}"
version="$(tr -d '[:space:]' < VERSION)"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::VERSION holds '$version', not a version like 1.2.3"
  exit 1
fi
tag="v$version"

mapfile -t shipped < <(git ls-files '*/action.yml' | xargs -r -n1 dirname | sort -u)
latest="$(git tag --list 'v*' --sort=-version:refname | head -1)"
tagged=false
git rev-parse -q --verify "refs/tags/$tag" > /dev/null && tagged=true

case "$mode" in
  check)
    if $tagged; then
      if ! git diff --quiet "$tag" HEAD -- "${shipped[@]}"; then
        echo "::error::Shipped files changed since $tag, but VERSION is still $version. Bump it and add a CHANGELOG.md entry."
        git diff --stat "$tag" HEAD -- "${shipped[@]}"
        exit 1
      fi
      echo "A merge releases nothing: $tag exists and no shipped file changed since."
      exit 0
    fi
    if [ -n "$latest" ] && [ "$(printf '%s\n%s\n' "${latest#v}" "$version" | sort -V | tail -1)" != "$version" ]; then
      echo "::error::VERSION $version is lower than the latest release, $latest."
      exit 1
    fi
    if ! grep -q "^## $version\b" CHANGELOG.md; then
      echo "::error::CHANGELOG.md has no '## $version' entry."
      exit 1
    fi
    echo "A merge tags $tag (latest release: ${latest:-none})."
    ;;
  tag)
    if $tagged; then
      echo "$tag exists; nothing to release."
      exit 0
    fi
    git tag "$tag" HEAD
    git push origin "refs/tags/$tag"
    echo "Released $tag."
    ;;
  *)
    echo "usage: release.sh check|tag" >&2
    exit 2
    ;;
esac
