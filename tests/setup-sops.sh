#!/usr/bin/env bash
# Tests for setup-sops/setup.sh, against a fake mirror on file:// URLs.
#
#   bash tests/setup-sops.sh
#
# Needs curl, sha256sum and awk. No network: the mirror's "sops" is a script that prints its
# version.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
setup="$here/../setup-sops/setup.sh"

case "$(uname -m)" in
  x86_64 | amd64) arch=amd64 other=arm64 ;;
  aarch64 | arm64) arch=arm64 other=amd64 ;;
  *) echo "no test fixture for $(uname -m)"; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

# The mirror: sops 1.2.3 and 1.2.4, each with a checksums file that, like the real one, lists
# every platform's file. The other platform comes first, so taking the first line would fail.
mirror="$tmp/mirror"
build_sops() {
  local v="$1" dir="$mirror/v$1"
  mkdir -p "$dir"
  printf '#!/usr/bin/env bash\necho "sops %s"\n' "$v" > "$dir/sops-v$v.linux.$arch"
  echo "the other platform's $v" > "$dir/sops-v$v.linux.$other"
  (cd "$dir" && sha256sum "sops-v$v.linux.$other" "sops-v$v.linux.$arch" > "sops-v$v.checksums.txt")
}
build_sops 1.2.3
build_sops 1.2.4
export SOPS_BASE_URL="file://$mirror"

# run NAME [VAR=VALUE...]: run setup.sh as a fresh job (its own RUNNER_TEMP and GITHUB_PATH)
# with the given inputs, logging to $tmp/NAME.log. Leaves $job set.
run() {
  local name="$1"
  shift
  job="$tmp/job-$name"
  mkdir -p "$job/runner"
  : > "$job/path"
  env RUNNER_TEMP="$job/runner" GITHUB_PATH="$job/path" SOPS_VERSION=1.2.3 "$@" \
    bash "$setup" > "$tmp/$name.log" 2>&1
}

# from_job CMD...: CMD as the job's later steps would find it through GITHUB_PATH
from_job() { PATH="$(cat "$job/path"):$PATH" "$@"; }

cache="$tmp/cache"
leftovers() { [ -n "$(find "$cache" -name '.*' -type f)" ]; }
asset() { echo "sops-v$1.linux.$arch"; }

# check NAME LOG CMD...: pass NAME if CMD succeeds, else fail it and show the log
check() {
  local name="$1" log="$2"
  shift 2
  if "$@"; then pass "$name"; else fail "$name"; cat "$tmp/$log.log"; fi
}

fresh() {
  run fresh CACHE_DIR="$cache" && [ "$(from_job sops --version)" = "sops 1.2.3" ] &&
    [ -f "$cache/$(asset 1.2.3)" ]
}
check "a first install puts sops on PATH, and caches it" fresh fresh

# With the cache filled, a job needs no network at all.
mv "$mirror" "$mirror.away"
cached() { run cached CACHE_DIR="$cache" && [ "$(from_job sops --version)" = "sops 1.2.3" ]; }
check "a cached version installs with the mirror unreachable" cached cached

# The stand-in is another working sops, so only the checksum can catch it.
cp "$mirror.away/v1.2.4/$(asset 1.2.4)" "$cache/$(asset 1.2.3)"
corrupt_offline() { ! run corrupt-offline CACHE_DIR="$cache" && [ ! -s "$job/path" ]; }
check "a corrupted cached binary is never used" corrupt-offline corrupt_offline
mv "$mirror.away" "$mirror"

corrupt() {
  run corrupt CACHE_DIR="$cache" && grep -q "failed its checksum" "$tmp/corrupt.log" &&
    cmp -s "$mirror/v1.2.3/$(asset 1.2.3)" "$cache/$(asset 1.2.3)" &&
    [ "$(from_job sops --version)" = "sops 1.2.3" ]
}
check "a corrupted cached binary is downloaded again" corrupt corrupt

echo "# tampered" >> "$mirror/v1.2.4/$(asset 1.2.4)"
tampered() {
  ! run tampered CACHE_DIR="$cache" SOPS_VERSION=1.2.4 &&
    grep -q "has sha256 .*, expected" "$tmp/tampered.log" &&
    [ ! -e "$cache/$(asset 1.2.4)" ] && [ ! -s "$job/path" ] && ! leftovers
}
check "a binary that fails its checksum is refused, not cached, and leaves nothing behind" tampered tampered

missing() {
  ! run missing CACHE_DIR="$cache" SOPS_VERSION=9.9.9 &&
    grep -q "is 9.9.9 a sops release" "$tmp/missing.log" && ! leftovers
}
check "a missing version fails the job and leaves nothing behind" missing missing

# A release whose checksums don't list this platform must not install unverified.
build_sops 1.2.5
sed -i "/linux.$arch\$/d" "$mirror/v1.2.5/sops-v1.2.5.checksums.txt"
unlisted() { ! run unlisted SOPS_VERSION=1.2.5 && grep -q "hold no sha256 for" "$tmp/unlisted.log"; }
check "a binary its release's checksums don't list is refused" unlisted unlisted

nocache() {
  run nocache && [ "$(from_job sops --version)" = "sops 1.2.3" ] &&
    [ -f "$job/runner/setup-sops/downloads/$(asset 1.2.3)" ]
}
check "without a cache directory the download stays in the job's own directory" nocache nocache

bad_version() { ! run bad-version SOPS_VERSION=v1.2.3 && grep -q "not of the form" "$tmp/bad-version.log"; }
check "a malformed version is refused" bad-version bad_version

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
