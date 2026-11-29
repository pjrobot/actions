#!/usr/bin/env bash
# Install a pinned TruffleHog and scan a git repository's whole history with it.
#
# Inputs, as environment variables:
#   TRUFFLEHOG_VERSION   version to install, without the leading v (required)
#   TRUFFLEHOG_RESULTS   result types that fail the scan (default: verified,unknown)
#   SCAN_PATH            repository to scan (default: .)
#   TRUFFLEHOG_BASE_URL  where releases are downloaded from (default: GitHub releases)
#
# Whole history rather than the pushed range: it is more coverage, it needs nothing from the
# event payload, and on a repository of ordinary size the scan takes seconds. The download
# dominates a run, not the scan.
set -euo pipefail

version="${TRUFFLEHOG_VERSION:?TRUFFLEHOG_VERSION is required}"
results="${TRUFFLEHOG_RESULTS:-verified,unknown}"
repo="${SCAN_PATH:-.}"
base_url="${TRUFFLEHOG_BASE_URL:-https://github.com/trufflesecurity/trufflehog/releases/download}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::TruffleHog version '$version' is not of the form 1.2.3"
  exit 1
fi

case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *)
    echo "::error::no TruffleHog build for architecture $(uname -m)"
    exit 1
    ;;
esac

# A shallow clone would scan only the commits it has, and pass while a secret sits further
# back in the history.
if [ "$(git -C "$repo" rev-parse --is-shallow-repository)" = true ]; then
  echo "::error::$repo is a shallow clone. Check it out with fetch-depth: 0 so the whole history is scanned."
  exit 1
fi

# Installed once per job: RUNNER_TEMP is the job's own directory.
tool_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/trufflehog-$version-$arch"
bin="$tool_dir/trufflehog"

# Bounded retries for a dropped connection or a 5xx, with an overall limit. A 404 (a wrong
# version) fails at once, and any failure after the retries is fatal.
fetch() {
  curl --fail --silent --show-error --location \
    --retry 5 --retry-delay 2 --retry-max-time 120 --retry-connrefused \
    --output "$2" "$1"
}

if [ ! -x "$bin" ]; then
  work="$(mktemp -d)"
  trap 'rm -rf "$work"' EXIT
  archive="trufflehog_${version}_linux_${arch}.tar.gz"
  sums="trufflehog_${version}_checksums.txt"

  fetch "$base_url/v$version/$archive" "$work/$archive"
  fetch "$base_url/v$version/$sums" "$work/$sums"

  # The checksum catches a truncated or corrupted download, which a retry can leave behind.
  if ! grep -E "^[0-9a-f]{64}  $archive\$" "$work/$sums" > "$work/expected"; then
    echo "::error::$sums has no checksum for $archive"
    exit 1
  fi
  (cd "$work" && sha256sum --check --strict --quiet expected)

  mkdir -p "$tool_dir"
  tar -xzf "$work/$archive" -C "$tool_dir" trufflehog
fi

"$bin" --version

# --no-update stops the binary updating itself, which would defeat the pin.
"$bin" git "file://$(cd "$repo" && pwd)" \
  --results="$results" \
  --fail \
  --no-update
