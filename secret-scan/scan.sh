#!/usr/bin/env bash
# Install a pinned TruffleHog and scan a git repository's whole history with it.
#
# Inputs, as environment variables:
#   TRUFFLEHOG_VERSION   version to install, without the leading v (required)
#   TRUFFLEHOG_RESULTS   result types that fail the scan (default: verified,unknown)
#   SCAN_PATH            repository to scan (default: .)
#   TRUFFLEHOG_BASELINE  file of accepted finding fingerprints, relative to SCAN_PATH
#                        (default: .trufflehog-baseline, used if present; empty for none)
#   TRUFFLEHOG_BASE_URL  where releases are downloaded from (default: GitHub releases)
#
# Whole history rather than the pushed range: it is more coverage, it needs nothing from the
# event payload, and on a repository of ordinary size the scan takes seconds. The download
# dominates a run, not the scan.
set -euo pipefail

cleanup=()
trap 'rm -rf "${cleanup[@]}"' EXIT

version="${TRUFFLEHOG_VERSION:?TRUFFLEHOG_VERSION is required}"
results="${TRUFFLEHOG_RESULTS:-verified,unknown}"
repo="${SCAN_PATH:-.}"
default_baseline=".trufflehog-baseline"
baseline="${TRUFFLEHOG_BASELINE-$default_baseline}"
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
  cleanup+=("$work")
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

# A finding is identified by a fingerprint: the sha256 of its detector name and raw result, as
# TruffleHog's JSON prints them. It doesn't depend on the commit, file or line, so a test
# credential copied into several commits is one entry, and the baseline holds no secret.
fingerprint() {
  printf '%s\n%s\n%s' "$1" "$2" "$3" | sha256sum | cut -d' ' -f1
}

# The value of a string field in one line of TruffleHog's JSON, still JSON-escaped, which is
# all a fingerprint needs. Empty when the field is absent.
json_str() {
  grep -oE "\"$1\":\"([^\"\\\\]|\\\\.)*\"" <<< "$2" | head -1 | sed -E "s/^\"$1\":\"//; s/\"\$//" || true
}

# Fingerprints already reviewed and accepted, one per line; anything after # is a comment.
declare -A accepted=()
if [ -n "$baseline" ]; then
  if [ -f "$repo/$baseline" ]; then
    while IFS= read -r entry; do
      entry="${entry%%#*}"
      entry="${entry//[[:space:]]/}"
      [ -z "$entry" ] && continue
      if [[ ! "$entry" =~ ^[0-9a-f]{64}$ ]]; then
        echo "::error::$baseline has a line that is not a sha256 fingerprint: $entry"
        exit 1
      fi
      accepted[$entry]=1
    done < "$repo/$baseline"
    echo "Baseline: ${#accepted[@]} accepted finding(s) from $baseline"
  elif [ "$baseline" != "$default_baseline" ]; then
    echo "::error::baseline file $baseline does not exist in $repo"
    exit 1
  fi
fi

findings="$(mktemp)"
cleanup+=("$findings")
# --no-update stops the binary updating itself, which would defeat the pin.
"$bin" git "file://$(cd "$repo" && pwd)" \
  --results="$results" \
  --json \
  --no-update > "$findings"

declare -A seen=() listed=()
new=()
while IFS= read -r line; do
  [ -z "$line" ] && continue
  detector="$(json_str DetectorName "$line")"
  fp="$(fingerprint "$detector" "$(json_str Raw "$line")" "$(json_str RawV2 "$line")")"
  file="$(json_str file "$line")"
  commit="$(json_str commit "$line")"
  lineno="$(grep -oE '"line":[0-9]+' <<< "$line" | head -1 | cut -d: -f2 || true)"
  verified="unverified"
  grep -q '"Verified":true' <<< "$line" && verified="VERIFIED LIVE"
  problem="$(json_str VerificationError "$line")"
  where="$file:${lineno:-?} in ${commit:0:12}"
  if [ -n "${accepted[$fp]:-}" ]; then
    echo "accepted  $detector at $where (baseline $fp)"
    seen[$fp]=1
  else
    echo "::error::$detector secret ($verified${problem:+, verification failed: $problem}) at $where"
    # One line per fingerprint, naming the first file it was found in.
    if [ -z "${listed[$fp]:-}" ]; then
      listed[$fp]=1
      new+=("$fp  # $detector, $file")
    fi
  fi
done < "$findings"

for fp in "${!accepted[@]}"; do
  [ -z "${seen[$fp]:-}" ] && echo "note: baseline entry $fp no longer matches any finding; it can be removed"
done

if [ "${#new[@]}" -gt 0 ]; then
  echo
  echo "${#new[@]} finding(s) not in the baseline. Rotate anything real. A finding reviewed and"
  echo "found harmless (a test credential, say) can be accepted by adding its line to ${baseline:-$default_baseline}:"
  echo
  printf '%s\n' "${new[@]}"
  # TruffleHog's own exit status for "found something", so callers see the same code as --fail.
  exit 183
fi
echo "No findings outside the baseline."
