#!/usr/bin/env bash
# Tests for secret-scan/scan.sh, run against throwaway repositories.
#
#   bash tests/secret-scan.sh
#
# Needs git, curl, tar, sha256sum and ssh-keygen, and network access to download TruffleHog
# (once; the later cases reuse it).
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
scan="$here/../secret-scan/scan.sh"
version="$(sed -n 's/^ *default: "\([0-9.]*\)"$/\1/p' "$here/../secret-scan/action.yml" | head -1)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export RUNNER_TEMP="$tmp/runner"
mkdir -p "$RUNNER_TEMP"
export TRUFFLEHOG_VERSION="$version"

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

new_repo() {
  local dir="$tmp/$1"
  git init -q -b main "$dir"
  git -C "$dir" config user.email test@example.invalid
  git -C "$dir" config user.name test
  git -C "$dir" config commit.gpgsign false
  echo "$dir"
}

commit() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }

# 1. A repository with nothing in it passes.
clean="$(new_repo clean)"
echo "hello" > "$clean/README.md"
commit "$clean" "readme"
if SCAN_PATH="$clean" bash "$scan" > "$tmp/clean.log" 2>&1; then
  pass "a clean repository passes"
else
  fail "a clean repository passes"; cat "$tmp/clean.log"
fi

# 2. A key buried in an earlier commit fails the scan. The key is generated here, so no
# secret is ever committed to this repository. It can't be verified as live, so the case
# asks for unverified results too: this tests that a finding fails the job, not TruffleHog's
# verification.
leaky="$(new_repo leaky)"
ssh-keygen -q -t ed25519 -N '' -C '' -f "$leaky/id_ed25519" > /dev/null
commit "$leaky" "add a key"
git -C "$leaky" rm -q id_ed25519 id_ed25519.pub
echo "gone" > "$leaky/README.md"
commit "$leaky" "remove the key"
# TruffleHog's --fail exits 183 when it reports a finding; anything else is a different failure.
status=0
SCAN_PATH="$leaky" TRUFFLEHOG_RESULTS=verified,unknown,unverified bash "$scan" > "$tmp/leaky.log" 2>&1 || status=$?
if [ "$status" -eq 183 ]; then
  pass "a key in the history fails the scan"
else
  fail "a key in the history fails the scan (exit $status, expected 183)"; cat "$tmp/leaky.log"
fi

# 3. A shallow clone is refused before anything is scanned.
git clone -q --depth 1 "file://$leaky" "$tmp/shallow"
if SCAN_PATH="$tmp/shallow" bash "$scan" > "$tmp/shallow.log" 2>&1; then
  fail "a shallow clone is refused"; cat "$tmp/shallow.log"
elif grep -q "shallow clone" "$tmp/shallow.log"; then
  pass "a shallow clone is refused"
else
  fail "a shallow clone is refused, naming the reason"; cat "$tmp/shallow.log"
fi

# 4. A malformed version is refused.
if SCAN_PATH="$clean" TRUFFLEHOG_VERSION="v$version" bash "$scan" > "$tmp/badver.log" 2>&1; then
  fail "a version with a leading v is refused"
else
  pass "a version with a leading v is refused"
fi

# 5. A download whose checksum does not match is fatal. A local mirror serves the real
# checksums file beside an archive that is not the real one.
mirror="$tmp/mirror/v$version"
mkdir -p "$mirror"
case "$(uname -m)" in x86_64 | amd64) arch=amd64 ;; *) arch=arm64 ;; esac
curl -fsSL -o "$mirror/trufflehog_${version}_checksums.txt" \
  "https://github.com/trufflesecurity/trufflehog/releases/download/v$version/trufflehog_${version}_checksums.txt"
echo "not trufflehog" > "$mirror/trufflehog_${version}_linux_${arch}.tar.gz"
if RUNNER_TEMP="$tmp/fresh" SCAN_PATH="$clean" TRUFFLEHOG_BASE_URL="file://$tmp/mirror" \
  bash "$scan" > "$tmp/badsum.log" 2>&1; then
  fail "a corrupted download is fatal"; cat "$tmp/badsum.log"
elif grep -q "FAILED" "$tmp/badsum.log"; then
  pass "a corrupted download is fatal"
else
  fail "a corrupted download is fatal, at the checksum"; cat "$tmp/badsum.log"
fi

# 6. A finding in the baseline is accepted, and the scan passes. The failing run in case 2
# printed the line to add; that line is the baseline.
grep -E '^[0-9a-f]{64}  # ' "$tmp/leaky.log" > "$leaky/.trufflehog-baseline" || true
commit "$leaky" "accept the old key"
if [ ! -s "$leaky/.trufflehog-baseline" ]; then
  fail "a failing scan prints the baseline line for its finding"; cat "$tmp/leaky.log"
elif SCAN_PATH="$leaky" TRUFFLEHOG_RESULTS=verified,unknown,unverified bash "$scan" > "$tmp/accepted.log" 2>&1 &&
  grep -q "^accepted " "$tmp/accepted.log"; then
  pass "a finding in the baseline is accepted"
else
  fail "a finding in the baseline is accepted"; cat "$tmp/accepted.log"
fi

# 7. A new finding still fails when a baseline exists.
ssh-keygen -q -t ed25519 -N '' -C '' -f "$leaky/second_key" > /dev/null
commit "$leaky" "add another key"
status=0
SCAN_PATH="$leaky" TRUFFLEHOG_RESULTS=verified,unknown,unverified bash "$scan" > "$tmp/second.log" 2>&1 || status=$?
if [ "$status" -eq 183 ] && grep -q "^accepted " "$tmp/second.log" && grep -q "1 finding(s) not in the baseline" "$tmp/second.log"; then
  pass "a new finding fails despite the baseline"
else
  fail "a new finding fails despite the baseline (exit $status)"; cat "$tmp/second.log"
fi

# 8. An entry that is not a fingerprint is refused rather than ignored.
echo "not-a-fingerprint" > "$clean/.trufflehog-baseline"
commit "$clean" "bad baseline"
if SCAN_PATH="$clean" bash "$scan" > "$tmp/badbase.log" 2>&1; then
  fail "a malformed baseline is refused"
elif grep -q "not a sha256 fingerprint" "$tmp/badbase.log"; then
  pass "a malformed baseline is refused"
else
  fail "a malformed baseline is refused, naming the reason"; cat "$tmp/badbase.log"
fi

# 9. A baseline named explicitly must exist; only the default may be absent.
if SCAN_PATH="$leaky" TRUFFLEHOG_BASELINE=missing-file bash "$scan" > "$tmp/nobase.log" 2>&1; then
  fail "a missing named baseline is refused"
elif grep -q "does not exist" "$tmp/nobase.log"; then
  pass "a missing named baseline is refused"
else
  fail "a missing named baseline is refused, naming the reason"; cat "$tmp/nobase.log"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
