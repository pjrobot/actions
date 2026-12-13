#!/usr/bin/env bash
# Tests for setup-uv/setup.sh, against a fake mirror on file:// URLs.
#
#   bash tests/setup-uv.sh
#
# Needs curl, tar, sha256sum and awk. No network: the mirror's "uv" and "uvx" are scripts
# that print their version.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
setup="$here/../setup-uv/setup.sh"

case "$(uname -m)" in
  x86_64 | amd64) target=x86_64-unknown-linux-gnu ;;
  aarch64 | arm64) target=aarch64-unknown-linux-gnu ;;
  *) echo "no test fixture for $(uname -m)"; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

# The mirror: uv 1.2.3 and 1.2.4, each with its .sha256 as uv publishes it.
mirror="$tmp/mirror"
archive="uv-$target.tar.gz"
build_uv() {
  local v="$1" stage="$tmp/stage-$1"
  mkdir -p "$stage/uv-$target" "$mirror/$v"
  printf '#!/usr/bin/env bash\necho "uv %s"\n' "$v" > "$stage/uv-$target/uv"
  printf '#!/usr/bin/env bash\necho "uvx %s"\n' "$v" > "$stage/uv-$target/uvx"
  chmod +x "$stage/uv-$target/uv" "$stage/uv-$target/uvx"
  tar -czf "$mirror/$v/$archive" -C "$stage" "uv-$target"
  (cd "$mirror/$v" && sha256sum "$archive" > "$archive.sha256")
}
build_uv 1.2.3
build_uv 1.2.4
export UV_BASE_URL="file://$mirror"

# run NAME [VAR=VALUE...]: run setup.sh as a fresh job (its own RUNNER_TEMP and GITHUB_PATH)
# with the given inputs, logging to $tmp/NAME.log. Leaves $job set.
run() {
  local name="$1"
  shift
  job="$tmp/job-$name"
  mkdir -p "$job/runner"
  : > "$job/path"
  env RUNNER_TEMP="$job/runner" GITHUB_PATH="$job/path" UV_VERSION=1.2.3 "$@" \
    bash "$setup" > "$tmp/$name.log" 2>&1
}

# from_job CMD...: CMD as the job's later steps would find it through GITHUB_PATH
from_job() { PATH="$(cat "$job/path"):$PATH" "$@"; }

cache="$tmp/cache"
leftovers() { find "$cache" -name '.*' -type f | grep -q .; }

# 1. A first install downloads, verifies and caches, and later steps find uv and uvx.
if run fresh CACHE_DIR="$cache" && [ "$(from_job uv --version)" = "uv 1.2.3" ] &&
  [ "$(from_job uvx --version)" = "uvx 1.2.3" ] && [ -f "$cache/uv-1.2.3-$archive" ]; then
  pass "a first install puts uv and uvx on PATH, and caches the archive"
else
  fail "a first install puts uv and uvx on PATH, and caches the archive"; cat "$tmp/fresh.log"
fi

# 2. With the cache filled, a job needs no network at all.
mv "$mirror" "$mirror.away"
if run cached CACHE_DIR="$cache" && [ "$(from_job uv --version)" = "uv 1.2.3" ]; then
  pass "a cached version installs with the mirror unreachable"
else
  fail "a cached version installs with the mirror unreachable"; cat "$tmp/cached.log"
fi

# 3. A cached archive that fails its checksum is not used: with the mirror unreachable the job
# fails... The stand-in is another valid archive, so only the checksum can catch it.
cp "$mirror.away/1.2.4/$archive" "$cache/uv-1.2.3-$archive"
if run corrupt-offline CACHE_DIR="$cache"; then
  fail "a corrupted cached archive is never used"; cat "$tmp/corrupt-offline.log"
else
  pass "a corrupted cached archive is never used"
fi
mv "$mirror.away" "$mirror"

# 4. ...and with the mirror back, it is downloaded again and the cache repaired.
if run corrupt CACHE_DIR="$cache" && grep -q "failed its checksum" "$tmp/corrupt.log" &&
  [ "$(sha256sum < "$mirror/1.2.3/$archive")" = "$(sha256sum < "$cache/uv-1.2.3-$archive")" ] &&
  [ "$(from_job uv --version)" = "uv 1.2.3" ]; then
  pass "a corrupted cached archive is downloaded again"
else
  fail "a corrupted cached archive is downloaded again"; cat "$tmp/corrupt.log"
fi

# 5. An archive that doesn't match the published checksum fails, says what it got, and is not
# cached.
echo tampered >> "$mirror/1.2.4/$archive"
if run tampered CACHE_DIR="$cache" UV_VERSION=1.2.4; then
  fail "an archive that fails its checksum is refused"; cat "$tmp/tampered.log"
elif grep -q "has sha256 .*, expected" "$tmp/tampered.log" && [ ! -e "$cache/uv-1.2.4-$archive" ] &&
  ! leftovers; then
  pass "an archive that fails its checksum is refused, not cached, and leaves nothing behind"
else
  fail "an archive that fails its checksum is refused, not cached, and leaves nothing behind"
  cat "$tmp/tampered.log"
fi

# 6. A version that isn't released fails, naming it, and leaves no temporary file in the cache.
if run missing CACHE_DIR="$cache" UV_VERSION=9.9.9; then
  fail "a missing version fails the job and leaves nothing behind"; cat "$tmp/missing.log"
elif grep -q "is 9.9.9 a uv release" "$tmp/missing.log" && ! leftovers; then
  pass "a missing version fails the job and leaves nothing behind"
else
  fail "a missing version fails the job and leaves nothing behind"; cat "$tmp/missing.log"
fi

# 7. Without a cache directory it still installs, keeping the download inside the job.
if run nocache && [ "$(from_job uv --version)" = "uv 1.2.3" ] &&
  [ -f "$job/runner/setup-uv/downloads/uv-1.2.3-$archive" ]; then
  pass "without a cache directory the download stays in the job's own directory"
else
  fail "without a cache directory the download stays in the job's own directory"; cat "$tmp/nocache.log"
fi

# 8. A malformed version is refused before anything is downloaded.
if run bad-version UV_VERSION=latest; then
  fail "a malformed version is refused"; cat "$tmp/bad-version.log"
elif grep -q "not of the form" "$tmp/bad-version.log"; then
  pass "a malformed version is refused"
else
  fail "a malformed version is refused"; cat "$tmp/bad-version.log"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
