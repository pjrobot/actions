#!/usr/bin/env bash
# Install a pinned Docker CLI, and optionally the buildx plugin, from checksum-verified
# downloads, keeping the downloads in a cache directory for the next job.
#
# Inputs, as environment variables:
#   DOCKER_VERSION   Docker CLI version, e.g. 29.10.1 (required)
#   DOCKER_SHA256    sha256 of the static archive; empty to use the published .sha256 file
#   BUILDX_VERSION   buildx plugin version without the v; empty for no buildx
#   CACHE_DIR        directory that keeps verified downloads between jobs; empty for none
#   DOCKER_BASE_URL  where static builds come from (default: download.docker.com)
#   BUILDX_BASE_URL  where buildx releases come from (default: GitHub releases)
#
# The cache holds the downloaded files as published, never an unpacked tree, and every file is
# checked against its checksum each time it is used, so a truncated or tampered file in a
# shared cache is downloaded again rather than run. A download goes to a temporary file in the
# cache and is renamed into place only once verified, so two jobs filling the cache at once
# can't see each other's half-written file.
#
# docker goes on PATH for the job's later steps (GITHUB_PATH); buildx goes in the user's CLI
# plugin directory. Neither touches a system directory.
set -euo pipefail
shopt -s inherit_errexit

version="${DOCKER_VERSION:?DOCKER_VERSION is required}"
pinned_sha="${DOCKER_SHA256:-}"
buildx="${BUILDX_VERSION:-}"
docker_base="${DOCKER_BASE_URL:-https://download.docker.com/linux/static/stable}"
buildx_base="${BUILDX_BASE_URL:-https://github.com/docker/buildx/releases/download}"
job_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-docker-cli"

for v in "$version" ${buildx:+"$buildx"}; do
  if [[ ! "$v" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "::error::version '$v' is not of the form 1.2.3"
    exit 1
  fi
done
if [ -n "$pinned_sha" ] && [[ ! "$pinned_sha" =~ ^[0-9a-f]{64}$ ]]; then
  echo "::error::sha256 '$pinned_sha' is not 64 lowercase hex digits"
  exit 1
fi

case "$(uname -m)" in
  x86_64 | amd64) docker_arch=x86_64 buildx_arch=amd64 ;;
  aarch64 | arm64) docker_arch=aarch64 buildx_arch=arm64 ;;
  *)
    echo "::error::no Docker CLI build for architecture $(uname -m)"
    exit 1
    ;;
esac

store="${CACHE_DIR:-$job_dir/downloads}"
mkdir -p "$store"

# Bounded retries for a dropped connection or a 5xx, with an overall limit. A 404 (a wrong
# version) fails at once, and any failure after the retries is fatal.
fetch() {
  curl --fail --silent --show-error --location \
    --retry 5 --retry-delay 2 --retry-max-time 120 --retry-connrefused \
    --output "$2" "$1"
}

sha_of() { sha256sum "$1" | cut -d' ' -f1; }

# expected_sha NAME FILE: the checksum FILE (a sha256sum-style list) gives for NAME
expected_sha() {
  # No {64}: mawk, Debian's default awk, has no interval expressions.
  awk -v n="$1" '{ f = $2; sub(/^\*/, "", f) }
    f == n && length($1) == 64 && $1 ~ /^[0-9a-f]+$/ { print $1; exit }' "$2"
}

# These run in command substitutions, where an EXIT trap does not fire and `set -e` does not
# hold under `if`, so every failure is handled where it happens and a temporary file never
# outlives a failed download.

# obtain URL NAME SHA: print the path of a verified copy of NAME in the store, downloading it
# if the store has none or has a bad one.
obtain() {
  local url="$1" name="$2" want="$3" dest="$store/$2" tmp got
  if [ -f "$dest" ]; then
    if [ "$(sha_of "$dest")" = "$want" ]; then
      echo "$dest"
      return 0
    fi
    echo "::warning::cached $name failed its checksum; downloading it again" >&2
  fi
  tmp="$(mktemp "$store/.$name.XXXXXX")" || return 1
  if ! fetch "$url" "$tmp"; then
    rm -f "$tmp"
    return 1
  fi
  got="$(sha_of "$tmp")"
  if [ "$got" != "$want" ]; then
    rm -f "$tmp"
    echo "::error::$name has sha256 $got, expected $want" >&2
    return 1
  fi
  mv -f "$tmp" "$dest" || { rm -f "$tmp"; return 1; }
  echo "$dest"
}

# checksums URL NAME: print the path of a release's checksum file in the store, downloading it
# once. It is trusted as fetched: it is what the archive is checked against, and it changes
# only with the version.
checksums() {
  local url="$1" name="$2" dest="$store/$2" tmp
  if [ ! -s "$dest" ]; then
    tmp="$(mktemp "$store/.$name.XXXXXX")" || return 1
    if ! fetch "$url" "$tmp"; then
      rm -f "$tmp"
      return 1
    fi
    mv -f "$tmp" "$dest" || { rm -f "$tmp"; return 1; }
  fi
  echo "$dest"
}

archive="docker-$version.tgz"
archive_url="$docker_base/$docker_arch/$archive"
if [ -n "$pinned_sha" ]; then
  want="$pinned_sha"
else
  if ! sums="$(checksums "$archive_url.sha256" "$archive.$docker_arch.sha256")"; then
    echo "::error::no published checksum for $archive; set the sha256 input to pin one"
    exit 1
  fi
  want="$(expected_sha "$archive" "$sums")"
  if [ -z "$want" ]; then
    echo "::error::$archive_url.sha256 has no checksum for $archive"
    exit 1
  fi
fi
if ! docker_tgz="$(obtain "$archive_url" "$archive.$docker_arch" "$want")"; then
  if [ -n "$pinned_sha" ]; then
    echo "::error::if Docker $version is the version you want, set sha256 to the one above"
  fi
  exit 1
fi

bin_dir="$job_dir/bin"
mkdir -p "$bin_dir"
tar -xzf "$docker_tgz" -C "$bin_dir" --strip-components=1 docker/docker
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$bin_dir" >> "$GITHUB_PATH"
fi
export PATH="$bin_dir:$PATH"
docker --version

if [ -n "$buildx" ]; then
  plugin="buildx-v$buildx.linux-$buildx_arch"
  if ! sums="$(checksums "$buildx_base/v$buildx/checksums.txt" "buildx-v$buildx.checksums.txt")"; then
    echo "::error::could not download buildx v$buildx's checksums.txt"
    exit 1
  fi
  want="$(expected_sha "$plugin" "$sums")"
  if [ -z "$want" ]; then
    echo "::error::buildx v$buildx's checksums.txt has no checksum for $plugin"
    exit 1
  fi
  if ! buildx_bin="$(obtain "$buildx_base/v$buildx/$plugin" "$plugin" "$want")"; then
    exit 1
  fi
  plugins="${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins"
  mkdir -p "$plugins"
  install -m 0755 "$buildx_bin" "$plugins/docker-buildx"
  docker buildx version
fi
