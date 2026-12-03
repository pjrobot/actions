#!/usr/bin/env bash
# Tests for setup-docker-cli/setup.sh, against a fake mirror on file:// URLs.
#
#   bash tests/setup-docker-cli.sh
#
# Needs curl, tar, sha256sum and awk. No network: the mirror's "docker" is a script that
# prints its version and hands `docker buildx` to the installed plugin, as the real CLI does.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
setup="$here/../setup-docker-cli/setup.sh"

case "$(uname -m)" in
  x86_64 | amd64) docker_arch=x86_64 buildx_arch=amd64 ;;
  aarch64 | arm64) docker_arch=aarch64 buildx_arch=arm64 ;;
  *) echo "no test fixture for $(uname -m)"; exit 1 ;;
esac

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

# The mirror: Docker 1.2.3 with a published .sha256, Docker 1.2.4 without one, buildx 0.1.0.
mirror="$tmp/mirror"
build_docker() {
  local v="$1" stage="$tmp/stage-$1"
  mkdir -p "$stage/docker" "$mirror/docker/$docker_arch"
  cat > "$stage/docker/docker" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = buildx ]; then
  shift
  exec "\${DOCKER_CONFIG:-\$HOME/.docker}/cli-plugins/docker-buildx" "\$@"
fi
echo "Docker version $v"
EOF
  chmod +x "$stage/docker/docker"
  tar -czf "$mirror/docker/$docker_arch/docker-$v.tgz" -C "$stage" docker
}
build_docker 1.2.3
build_docker 1.2.4
(cd "$mirror/docker/$docker_arch" && sha256sum --binary docker-1.2.3.tgz > docker-1.2.3.tgz.sha256)
sha_124="$(sha256sum "$mirror/docker/$docker_arch/docker-1.2.4.tgz" | cut -d' ' -f1)"

mkdir -p "$mirror/buildx/v0.1.0"
plugin="buildx-v0.1.0.linux-$buildx_arch"
printf '#!/usr/bin/env bash\necho "github.com/docker/buildx v0.1.0"\n' > "$mirror/buildx/v0.1.0/$plugin"
(cd "$mirror/buildx/v0.1.0" && sha256sum --binary "$plugin" > checksums.txt)

export DOCKER_BASE_URL="file://$mirror/docker"
export BUILDX_BASE_URL="file://$mirror/buildx"

# run NAME [VAR=VALUE...]: run setup.sh as a fresh job (its own RUNNER_TEMP, HOME and
# GITHUB_PATH) with the given inputs, logging to $tmp/NAME.log. Leaves $job set.
run() {
  local name="$1"
  shift
  job="$tmp/job-$name"
  mkdir -p "$job/runner" "$job/home"
  : > "$job/path"
  env RUNNER_TEMP="$job/runner" HOME="$job/home" GITHUB_PATH="$job/path" \
    DOCKER_VERSION=1.2.3 "$@" bash "$setup" > "$tmp/$name.log" 2>&1
}

# docker_from_job: the docker the job's later steps would find through GITHUB_PATH
docker_from_job() { PATH="$(cat "$job/path"):$PATH" HOME="$job/home" docker "$@"; }

cache="$tmp/cache"
leftovers() { find "$cache" -name '.*' -type f | grep -q .; }

# 1. A first install downloads, verifies and caches, and later steps find docker and buildx.
if run fresh CACHE_DIR="$cache" BUILDX_VERSION=0.1.0 &&
  [ "$(docker_from_job --version)" = "Docker version 1.2.3" ] &&
  [ "$(docker_from_job buildx version)" = "github.com/docker/buildx v0.1.0" ] &&
  [ -f "$cache/docker-1.2.3.tgz.$docker_arch" ] && [ -f "$cache/$plugin" ]; then
  pass "a first install puts docker on PATH and buildx in the plugin directory, and caches both"
else
  fail "a first install puts docker on PATH and buildx in the plugin directory, and caches both"
  cat "$tmp/fresh.log"
fi

# 2. With the cache filled, a job needs no network at all.
mv "$mirror" "$mirror.away"
if run cached CACHE_DIR="$cache" BUILDX_VERSION=0.1.0 &&
  [ "$(docker_from_job --version)" = "Docker version 1.2.3" ]; then
  pass "a cached version installs with the mirror unreachable"
else
  fail "a cached version installs with the mirror unreachable"; cat "$tmp/cached.log"
fi

# 3. A cached archive that fails its checksum is not used: with the mirror unreachable the
# job fails... The stand-in is another valid archive, so only the checksum can catch it.
cp "$mirror.away/docker/$docker_arch/docker-1.2.4.tgz" "$cache/docker-1.2.3.tgz.$docker_arch"
if run corrupt-offline CACHE_DIR="$cache"; then
  fail "a corrupted cached archive is never used"; cat "$tmp/corrupt-offline.log"
else
  pass "a corrupted cached archive is never used"
fi
mv "$mirror.away" "$mirror"

# 4. ...and with the mirror back, it is downloaded again and the cache repaired.
if run corrupt CACHE_DIR="$cache" && grep -q "failed its checksum" "$tmp/corrupt.log" &&
  (cd "$mirror/docker/$docker_arch" && [ "$(sha256sum < docker-1.2.3.tgz)" = "$(sha256sum < "$cache/docker-1.2.3.tgz.$docker_arch")" ]); then
  pass "a corrupted cached archive is downloaded again"
else
  fail "a corrupted cached archive is downloaded again"; cat "$tmp/corrupt.log"
fi

# 5. A pinned sha256 that doesn't match fails, says what the archive's sha256 is, and caches
# nothing.
if run wrong-pin CACHE_DIR="$cache" DOCKER_VERSION=1.2.4 DOCKER_SHA256="$(printf '0%.0s' {1..64})"; then
  fail "a wrong pinned sha256 fails"; cat "$tmp/wrong-pin.log"
elif grep -q "has sha256 $sha_124" "$tmp/wrong-pin.log" && [ ! -e "$cache/docker-1.2.4.tgz.$docker_arch" ]; then
  pass "a wrong pinned sha256 fails, prints the archive's sha256, and caches nothing"
else
  fail "a wrong pinned sha256 fails, prints the archive's sha256, and caches nothing"; cat "$tmp/wrong-pin.log"
fi

# 6. A release with no published checksum needs a pin, and installs with one.
if run unpinned CACHE_DIR="$cache" DOCKER_VERSION=1.2.4; then
  fail "a release without a published checksum is refused unless pinned"; cat "$tmp/unpinned.log"
elif grep -q "set the sha256 input" "$tmp/unpinned.log" &&
  run pinned CACHE_DIR="$cache" DOCKER_VERSION=1.2.4 DOCKER_SHA256="$sha_124" &&
  [ "$(docker_from_job --version)" = "Docker version 1.2.4" ]; then
  pass "a release without a published checksum is refused unless pinned"
else
  fail "a release without a published checksum is refused unless pinned"
  cat "$tmp/unpinned.log" "$tmp/pinned.log" 2>/dev/null
fi

# 7. A buildx binary that doesn't match its release's checksums.txt is not installed.
cache2="$tmp/cache2"
echo tampered >> "$mirror/buildx/v0.1.0/$plugin"
if run bad-buildx CACHE_DIR="$cache2" BUILDX_VERSION=0.1.0; then
  fail "a buildx that fails its checksum is not installed"; cat "$tmp/bad-buildx.log"
elif [ ! -e "$job/home/.docker/cli-plugins/docker-buildx" ] && [ ! -e "$cache2/$plugin" ]; then
  pass "a buildx that fails its checksum is not installed"
else
  fail "a buildx that fails its checksum is not installed"; cat "$tmp/bad-buildx.log"
fi
(cd "$mirror/buildx/v0.1.0" && printf '#!/usr/bin/env bash\necho "github.com/docker/buildx v0.1.0"\n' > "$plugin")

# 8. A missing version fails without leaving a temporary file in the cache.
if run missing CACHE_DIR="$cache" DOCKER_VERSION=9.9.9 DOCKER_SHA256="$sha_124"; then
  fail "a failed download fails the job and leaves nothing behind"; cat "$tmp/missing.log"
elif leftovers; then
  fail "a failed download fails the job and leaves nothing behind"; find "$cache" -name '.*'
else
  pass "a failed download fails the job and leaves nothing behind"
fi

# 9. Without a cache directory it still installs, keeping the download inside the job.
if run nocache && [ "$(docker_from_job --version)" = "Docker version 1.2.3" ] &&
  [ -f "$job/runner/setup-docker-cli/downloads/docker-1.2.3.tgz.$docker_arch" ]; then
  pass "without a cache directory the download stays in the job's own directory"
else
  fail "without a cache directory the download stays in the job's own directory"; cat "$tmp/nocache.log"
fi

# 10. A malformed version or sha256 is refused before anything is downloaded.
if run bad-version DOCKER_VERSION=latest || run bad-sha DOCKER_SHA256=abc; then
  fail "a malformed version or sha256 is refused"
elif grep -q "not of the form" "$tmp/bad-version.log" && grep -q "64 lowercase hex" "$tmp/bad-sha.log"; then
  pass "a malformed version or sha256 is refused"
else
  fail "a malformed version or sha256 is refused"; cat "$tmp/bad-version.log" "$tmp/bad-sha.log"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
