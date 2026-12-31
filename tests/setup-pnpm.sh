#!/usr/bin/env bash
# Tests for setup-pnpm/setup.sh, against throwaway projects.
#
#   bash tests/setup-pnpm.sh
#
# Needs node. npm and pnpm are stubs on PATH, so there is no network: the stub pnpm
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
cat > "$bin/npm" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$NPM_LOG"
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
chmod +x "$bin/npm" "$bin/pnpm"

# run <name> <package.json content or "none"> <pnpm version>: runs setup.sh in a new project,
# leaving its output in $out and its GITHUB_OUTPUT in $gh_out. Returns setup.sh's status.
run() {
  local dir="$tmp/$1"
  mkdir -p "$dir"
  [ "$2" = none ] || printf '%s\n' "$2" > "$dir/package.json"
  gh_out="$dir/github-output"
  : > "$gh_out"
  export NPM_LOG="$dir/npm.log"
  : > "$NPM_LOG"
  set +e
  out="$(cd "$dir" && PATH="$bin:$PATH" FAKE_PNPM_VERSION="$3" GITHUB_OUTPUT="$gh_out" \
    STORE_DIR="${STORE_DIR:-}" bash "$setup" 2>&1)"
  local status=$?
  set -e
  return $status
}

if run pinned '{"packageManager":"pnpm@11.18.0"}' 11.18.0 \
  && grep -qx 'store-path=/fake/store' "$gh_out" && grep -q ' pnpm@11.18.0$' "$NPM_LOG"; then
  pass "a pinned pnpm is installed, and the store path is an output"
else
  fail "a pinned pnpm is installed, and the store path is an output: $out"
fi

if run hashed '{"packageManager":"pnpm@11.18.0+sha512.abc"}' 11.18.0 \
  && grep -q ' pnpm@11.18.0$' "$NPM_LOG"; then
  pass "a pin with a +sha512 hash installs that version"
else
  fail "a pin with a +sha512 hash installs that version: $out"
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

if ! run mismatch '{"packageManager":"pnpm@11.18.0"}' 10.0.0 && grep -q "pnpm on PATH is pnpm@10.0.0" <<<"$out" \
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
