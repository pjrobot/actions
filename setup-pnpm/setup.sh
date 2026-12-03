#!/usr/bin/env bash
# Enable the pnpm that package.json's packageManager pins, through corepack, and report the
# store directory for the cache step.
#
# Run in the directory holding package.json. Needs node (with corepack) on PATH, as
# actions/setup-node leaves it. Writes `store-path` to GITHUB_OUTPUT.
#
# It refuses a package.json without a pnpm packageManager pin: corepack would otherwise fetch
# whatever pnpm it defaults to, and the lockfile could be read by a pnpm that didn't write it.
set -euo pipefail
shopt -s inherit_errexit

if [ ! -f package.json ]; then
  echo "::error::no package.json in $(pwd)"
  exit 1
fi

pin="$(node -p 'require("./package.json").packageManager ?? ""')"
if [[ ! "$pin" =~ ^pnpm@[0-9]+\.[0-9]+\.[0-9]+ ]]; then
  echo "::error::package.json's packageManager is '${pin}', not an exact pnpm@x.y.z pin"
  exit 1
fi

# Node 24 still ships corepack; it reads the pin above when pnpm first runs.
corepack enable
installed="pnpm@$(pnpm --version)"
if [ "${pin%%+*}" != "$installed" ]; then
  echo "::error::corepack gave $installed, but package.json pins ${pin%%+*}"
  exit 1
fi

store="$(pnpm store path --silent)"
echo "node $(node --version), $installed, store $store"
echo "store-path=$store" >> "${GITHUB_OUTPUT:-/dev/null}"
