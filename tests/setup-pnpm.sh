#!/usr/bin/env bash
# Tests for setup-pnpm/setup.sh, against throwaway projects.
#
#   bash tests/setup-pnpm.sh
#
# Needs node. corepack and pnpm are stubs on PATH, so there is no network: the stub pnpm
# reports the version in $FAKE_PNPM_VERSION and a fixed store path.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
setup="$here/../setup-pnpm/setup.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

bin="$tmp/bin"
mkdir -p "$bin"
cat > "$bin/corepack" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$COREPACK_LOG"
STUB
cat > "$bin/pnpm" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  --version) echo "$FAKE_PNPM_VERSION" ;;
  "store path --silent") echo "/fake/store" ;;
  "store path --silent --store-dir "*) echo "$5/v11" ;;
  *) echo "unexpected pnpm $*" >&2; exit 2 ;;
esac
STUB
chmod +x "$bin/corepack" "$bin/pnpm"

# run <name> <package.json content or "none"> <pnpm version>: runs setup.sh in a new project,
# leaving its output in $out and its GITHUB_OUTPUT in $gh_out. Returns setup.sh's status.
run() {
  local dir="$tmp/$1"
  mkdir -p "$dir"
  [ "$2" = none ] || printf '%s\n' "$2" > "$dir/package.json"
  gh_out="$dir/github-output"
  : > "$gh_out"
  export COREPACK_LOG="$dir/corepack.log"
  : > "$COREPACK_LOG"
  set +e
  out="$(cd "$dir" && PATH="$bin:$PATH" FAKE_PNPM_VERSION="$3" GITHUB_OUTPUT="$gh_out" \
    STORE_DIR="${STORE_DIR:-}" bash "$setup" 2>&1)"
  local status=$?
  set -e
  return $status
}

if run pinned '{"packageManager":"pnpm@11.18.0"}' 11.18.0 \
  && grep -qx 'store-path=/fake/store' "$gh_out" && grep -qx 'enable' "$COREPACK_LOG"; then
  pass "a pinned pnpm is enabled, and the store path is an output"
else
  fail "a pinned pnpm is enabled, and the store path is an output: $out"
fi

if run hashed '{"packageManager":"pnpm@11.18.0+sha512.abc"}' 11.18.0; then
  pass "a pin with a +sha512 hash is accepted"
else
  fail "a pin with a +sha512 hash is accepted: $out"
fi

if ! run no-package none 11.18.0 && grep -q "no package.json" <<<"$out"; then
  pass "no package.json is refused"
else
  fail "no package.json is refused: $out"
fi

if ! run no-pin '{"name":"x"}' 11.18.0 && grep -q "not an exact pnpm" <<<"$out"; then
  pass "a package.json with no packageManager is refused"
else
  fail "a package.json with no packageManager is refused: $out"
fi

if ! run npm-pin '{"packageManager":"npm@10.9.0"}' 11.18.0 && grep -q "not an exact pnpm" <<<"$out"; then
  pass "an npm packageManager is refused"
else
  fail "an npm packageManager is refused: $out"
fi

if ! run range '{"packageManager":"pnpm@11"}' 11.18.0 && grep -q "not an exact pnpm" <<<"$out"; then
  pass "a pnpm pin that isn't x.y.z is refused"
else
  fail "a pnpm pin that isn't x.y.z is refused: $out"
fi

if ! run mismatch '{"packageManager":"pnpm@11.18.0"}' 10.0.0 && grep -q "corepack gave pnpm@10.0.0" <<<"$out" \
  && ! grep -q store-path "$gh_out"; then
  pass "a pnpm that doesn't match the pin fails, with no store path"
else
  fail "a pnpm that doesn't match the pin fails, with no store path: $out"
fi

if STORE_DIR="$tmp/kept/store" run kept '{"packageManager":"pnpm@11.18.0"}' 11.18.0 \
  && grep -qx "store-path=$tmp/kept/store/v11" "$gh_out" && [ -d "$tmp/kept/store" ]; then
  pass "store-dir is created, and the store inside it is the output"
else
  fail "store-dir is created, and the store inside it is the output: $out"
fi

# A Node without corepack (25 and later): a PATH holding only what setup.sh needs, where the stub
# npm "installs" the stub corepack.
bare="$tmp/bare"
mkdir -p "$bare"
for tool in bash env node mkdir cp; do ln -s "$(command -v "$tool")" "$bare/$tool"; done
cp "$bin/pnpm" "$bare/pnpm"
cat > "$bare/npm" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "\$NPM_LOG"
cp "$bin/corepack" "$bare/corepack"
STUB
chmod +x "$bare/npm"
export NPM_LOG="$tmp/npm.log"

# run_bare <name> <corepack version>
run_bare() {
  local dir="$tmp/$1"
  mkdir -p "$dir"
  rm -f "$bare/corepack"
  : > "$NPM_LOG"
  printf '%s\n' '{"packageManager":"pnpm@11.18.0"}' > "$dir/package.json"
  export COREPACK_LOG="$dir/corepack.log"
  : > "$COREPACK_LOG"
  set +e
  out="$(cd "$dir" && PATH="$bare" FAKE_PNPM_VERSION=11.18.0 GITHUB_OUTPUT="$dir/github-output" \
    STORE_DIR="" COREPACK_VERSION="$2" bash "$setup" 2>&1)"
  local status=$?
  set -e
  return $status
}

if run_bare no-corepack 0.37.0 && grep -q 'corepack@0.37.0$' "$NPM_LOG" && grep -qx enable "$COREPACK_LOG"; then
  pass "a node without corepack gets the pinned one"
else
  fail "a node without corepack gets the pinned one: $out"
fi

if ! run_bare bad-corepack latest && grep -q "not x.y.z" <<<"$out" && [ ! -s "$NPM_LOG" ]; then
  pass "a corepack-version that isn't x.y.z is refused"
else
  fail "a corepack-version that isn't x.y.z is refused: $out"
fi

if ! STORE_DIR="relative/store" run relative '{"packageManager":"pnpm@11.18.0"}' 11.18.0 \
  && grep -q "not an absolute path" <<<"$out" && ! grep -q store-path "$gh_out"; then
  pass "a relative store-dir is refused"
else
  fail "a relative store-dir is refused: $out"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
