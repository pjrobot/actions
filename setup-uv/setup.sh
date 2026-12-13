#!/usr/bin/env bash
# Install a pinned uv and uvx from a checksum-verified download, keeping the download in a
# cache directory for the next job.
#
# Inputs, as environment variables:
#   UV_VERSION   uv version, e.g. 0.13.14 (required)
#   CACHE_DIR    directory that keeps verified downloads between jobs; empty for none
#   UV_BASE_URL  where releases come from (default: uv's GitHub releases)
#
# The cache holds the archive as published, and it is checked against the release's .sha256
# each time it is used, so a truncated or altered file in a shared cache is downloaded again
# rather than run. A download goes to a temporary file in the cache and is renamed into place
# only once verified, so two jobs filling the cache at once can't see each other's half-written
# file. uv and uvx go on PATH for the job's later steps (GITHUB_PATH); no system directory is
# touched.
set -euo pipefail
shopt -s inherit_errexit

version="${UV_VERSION:?UV_VERSION is required}"
base="${UV_BASE_URL:-https://github.com/astral-sh/uv/releases/download}"
job_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-uv"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::version '$version' is not of the form 1.2.3"
  exit 1
fi

case "$(uname -m)" in
  x86_64 | amd64) target=x86_64-unknown-linux-gnu ;;
  aarch64 | arm64) target=aarch64-unknown-linux-gnu ;;
  *)
    echo "::error::no uv build for architecture $(uname -m)"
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

archive="uv-$target.tar.gz"
url="$base/$version/$archive"
cached="$store/uv-$version-$archive"

# The release's .sha256 is kept in the store beside the archive. It is trusted as fetched: it
# is what the archive is checked against, and it changes only with the version. Once both are
# cached, a job needs no network for this version.
sums="$store/uv-$version-$archive.sha256"
if [ ! -s "$sums" ]; then
  tmp_sums="$(mktemp "$store/.uv-$version.sha256.XXXXXX")"
  if ! fetch "$url.sha256" "$tmp_sums"; then
    rm -f "$tmp_sums"
    echo "::error::could not download $url.sha256; is $version a uv release?"
    exit 1
  fi
  mv -f "$tmp_sums" "$sums"
fi
want="$(awk '{ print $1; exit }' "$sums")"
if [[ ! "$want" =~ ^[0-9a-f]{64}$ ]]; then
  rm -f "$sums"
  echo "::error::$url.sha256 holds no sha256"
  exit 1
fi

# A cached copy that fails its checksum is left in place until a verified one replaces it.
fresh=1
if [ -f "$cached" ]; then
  if [ "$(sha_of "$cached")" = "$want" ]; then
    fresh=0
  else
    echo "::warning::cached $archive failed its checksum; downloading it again"
  fi
fi
if [ "$fresh" = 1 ]; then
  tmp="$(mktemp "$store/.$archive.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  fetch "$url" "$tmp"
  got="$(sha_of "$tmp")"
  if [ "$got" != "$want" ]; then
    echo "::error::$archive has sha256 $got, expected $want"
    exit 1
  fi
  mv -f "$tmp" "$cached"
fi

bin_dir="$job_dir/bin"
mkdir -p "$bin_dir"
tar -xzf "$cached" -C "$bin_dir" --strip-components=1 "uv-$target/uv" "uv-$target/uvx"
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$bin_dir" >> "$GITHUB_PATH"
fi
"$bin_dir/uv" --version
