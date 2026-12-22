#!/usr/bin/env bash
# Install a pinned sops from a checksum-verified download, keeping the download in a cache
# directory for the next job.
#
# Inputs, as environment variables:
#   SOPS_VERSION   sops version, e.g. 3.13.3 (required)
#   CACHE_DIR      directory that keeps verified downloads between jobs; empty for none
#   SOPS_BASE_URL  where releases come from (default: sops's GitHub releases)
#
# The cache holds the binary as published, and it is checked against the release's checksums
# file each time it is used, so a truncated or altered file in a shared cache is downloaded
# again rather than run. A download goes to a temporary file in the cache and is renamed into
# place only once verified, so two jobs filling the cache at once can't see each other's
# half-written file. sops goes on PATH for the job's later steps (GITHUB_PATH); no system
# directory is touched.
#
# sops reads age keys itself, so decrypting an age-encrypted file needs no age install.
set -euo pipefail
shopt -s inherit_errexit

version="${SOPS_VERSION:?SOPS_VERSION is required}"
base="${SOPS_BASE_URL:-https://github.com/getsops/sops/releases/download}"
job_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-sops"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::version '$version' is not of the form 1.2.3"
  exit 1
fi

case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *)
    echo "::error::no sops build for architecture $(uname -m)"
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

asset="sops-v$version.linux.$arch"
url="$base/v$version/$asset"
cached="$store/$asset"

# The release's checksums file is kept in the store beside the binary. It is trusted as
# fetched: it is what the binary is checked against, and it changes only with the version.
# Once both are cached, a job needs no network for this version.
sums="$store/sops-v$version.checksums.txt"
if [ ! -s "$sums" ]; then
  tmp_sums="$(mktemp "$store/.sops-$version.checksums.XXXXXX")"
  if ! fetch "$base/v$version/sops-v$version.checksums.txt" "$tmp_sums"; then
    rm -f "$tmp_sums"
    echo "::error::could not download the checksums for $version; is $version a sops release?"
    exit 1
  fi
  mv -f "$tmp_sums" "$sums"
fi
# An exact match on the file name: the list also names the other platforms' files.
want="$(awk -v name="$asset" '$2 == name || $2 == "*" name { print $1; exit }' "$sums")"
if [[ ! "$want" =~ ^[0-9a-f]{64}$ ]]; then
  rm -f "$sums"
  echo "::error::the checksums for $version hold no sha256 for $asset"
  exit 1
fi

# A cached copy that fails its checksum is left in place until a verified one replaces it.
fresh=1
if [ -f "$cached" ]; then
  if [ "$(sha_of "$cached")" = "$want" ]; then
    fresh=0
  else
    echo "::warning::cached $asset failed its checksum; downloading it again"
  fi
fi
if [ "$fresh" = 1 ]; then
  tmp="$(mktemp "$store/.$asset.XXXXXX")"
  trap 'rm -f "$tmp"' EXIT
  fetch "$url" "$tmp"
  got="$(sha_of "$tmp")"
  if [ "$got" != "$want" ]; then
    echo "::error::$asset has sha256 $got, expected $want"
    exit 1
  fi
  mv -f "$tmp" "$cached"
fi

bin_dir="$job_dir/bin"
mkdir -p "$bin_dir"
install -m 755 "$cached" "$bin_dir/sops"
if [ -n "${GITHUB_PATH:-}" ]; then
  echo "$bin_dir" >> "$GITHUB_PATH"
fi
# --disable-version-check: sops 3 otherwise asks GitHub for the latest release here.
"$bin_dir/sops" --disable-version-check --version
