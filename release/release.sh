#!/usr/bin/env bash
# The version in a file is the release. `check` says what a merge would release and fails if a
# shipped file changed without a version bump; `tag` tags the release once, on main.
#
#   RELEASE_MODE         check or tag (or the first argument)
#   RELEASE_SHIPPED      git pathspecs, one per line, of the files a consumer receives
#   RELEASE_VERSION_FILE file holding the version, like 1.2.3
#   RELEASE_CHANGELOG    changelog that must have a "## <version>" heading for a new version
#   RELEASE_TAG_PREFIX   tag prefix; the tag is <prefix><version>
#
# Needs a full clone with its tags. Writes version, tag and release (true when the tag is new)
# to $GITHUB_OUTPUT when that is set.
set -euo pipefail

mode="${1:-${RELEASE_MODE:-}}"
shipped_spec="${RELEASE_SHIPPED:-.}"
version_file="${RELEASE_VERSION_FILE:-VERSION}"
changelog="${RELEASE_CHANGELOG:-CHANGELOG.md}"
prefix="${RELEASE_TAG_PREFIX-v}"

case "$mode" in
  check|tag) ;;
  *) echo "::error::mode is '$mode', not check or tag"; exit 2 ;;
esac

if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
  echo "::error::This is a shallow clone. Check out with fetch-depth: 0, so the tags and history are there to compare."
  exit 1
fi

if [ ! -f "$version_file" ]; then
  echo "::error::$version_file does not exist."
  exit 1
fi
version="$(tr -d '[:space:]' < "$version_file")"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::$version_file holds '$version', not a version like 1.2.3"
  exit 1
fi
tag="$prefix$version"

shipped=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -n "$line" ] && shipped+=("$line")
done <<< "$shipped_spec"
if [ "${#shipped[@]}" -eq 0 ]; then
  echo "::error::shipped lists no paths."
  exit 1
fi

# Only tags of this prefix followed by a version count, so packages with their own prefixes in
# one repository don't see each other's releases.
latest="$(git tag --list "$prefix*" --sort=-version:refname \
  | grep -E "^${prefix//./\\.}[0-9]+\.[0-9]+\.[0-9]+$" | head -1 || true)"
tagged=false
git rev-parse -q --verify "refs/tags/$tag" > /dev/null && tagged=true

output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    { echo "version=$version"; echo "tag=$tag"; echo "release=$1"; } >> "$GITHUB_OUTPUT"
  fi
}

if [ "$mode" = check ]; then
  if $tagged; then
    if ! git diff --quiet "$tag" HEAD -- "${shipped[@]}"; then
      echo "::error::Shipped files changed since $tag, but $version_file is still $version. Bump it and add a $changelog entry."
      git diff --stat "$tag" HEAD -- "${shipped[@]}"
      exit 1
    fi
    echo "A merge releases nothing: $tag exists and no shipped file changed since."
    output false
    exit 0
  fi
  if [ -n "$latest" ] && [ "$(printf '%s\n%s\n' "${latest#"$prefix"}" "$version" | sort -V | tail -1)" != "$version" ]; then
    echo "::error::$version_file holds $version, lower than the latest release, $latest."
    exit 1
  fi
  if ! grep -qE "^## ${version//./\\.}([[:space:]]|$)" "$changelog" 2> /dev/null; then
    echo "::error::$changelog has no '## $version' entry."
    exit 1
  fi
  echo "A merge tags $tag (latest release: ${latest:-none})."
  output true
  exit 0
fi

if $tagged; then
  echo "$tag exists; nothing to release."
  output false
  exit 0
fi
git tag "$tag" HEAD
git push origin "refs/tags/$tag"
echo "Released $tag."
output true
