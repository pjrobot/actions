#!/usr/bin/env bash
# Install the pnpm that package.json's packageManager pins, from npm, and report the store
# directory: the cache step's path, or the store kept in $STORE_DIR when that is set.
#
# Run in the directory holding package.json. Needs node and npm on PATH, as actions/setup-node
# leaves them. Writes `store-path` to GITHUB_OUTPUT.
#
# STORE_DIR, when set, must be an absolute path; it is created if missing. pnpm keeps one store
# there for every lockfile, so the cache action, which saves a full copy per lockfile, is
# skipped.
#
# It refuses a package.json without a pnpm packageManager pin: without one, the
# lockfile could be read by a pnpm that didn't write it.
set -euo pipefail
shopt -s inherit_errexit

store_dir="${STORE_DIR:-}"
if [ -n "$store_dir" ] && [[ "$store_dir" != /* ]]; then
  echo "::error::store-dir '${store_dir}' is not an absolute path"
  exit 1
fi

if [ ! -f package.json ]; then
  echo "::error::no package.json in $(pwd)"
  exit 1
fi

pin="$(node -p 'require("./package.json").packageManager ?? ""')"
if [[ ! "$pin" =~ ^pnpm@[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  echo "::error::package.json's packageManager is '${pin}', not an exact pnpm@x.y.z pin"
  exit 1
fi

# npm checks the package against the registry's integrity hash. --force replaces a pnpm that is
# already there, such as the one `corepack enable` leaves, which npm otherwise refuses to touch.
npm install --global --force --no-audit --no-fund --fetch-retries 5 "${pin%%+*}"
installed="pnpm@$(pnpm --version)"
if [ "${pin%%+*}" != "$installed" ]; then
  echo "::error::pnpm on PATH is $installed, but package.json pins ${pin%%+*}"
  exit 1
fi

if [ -n "$store_dir" ]; then
  mkdir -p "$store_dir"
  store="$(pnpm store path --silent --store-dir "$store_dir")"
else
  store="$(pnpm store path --silent)"
fi
echo "node $(node --version), $installed, store $store"
echo "store-path=$store" >> "${GITHUB_OUTPUT:-/dev/null}"
