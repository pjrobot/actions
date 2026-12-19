#!/usr/bin/env bash
# Tests for ssh-trigger/trigger.sh, with a stub ssh on PATH.
#
#   bash tests/ssh-trigger.sh
#
# The stub records its arguments, the key file it was given, that file's mode and content, and
# exits with $FAKE_SSH_STATUS. No network, and no real key: the "key" is armour around a line
# of text, assembled here so this file holds no literal key armour either.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
trigger="$here/../ssh-trigger/trigger.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

kind="OPENSSH PRIVATE KEY"
key="$(printf -- '-----BEGIN %s-----\nnot-a-real-key\n-----END %s-----' "$kind" "$kind")"
known="$tmp/known_hosts"
echo "192.0.2.1 ssh-ed25519 AAAAnotarealhostkey" > "$known"

bin="$tmp/bin"
mkdir -p "$bin"
cat > "$bin/ssh" <<'STUB'
#!/usr/bin/env bash
log="$SSH_LOG"
printf '%s\n' "$@" > "$log.args"
while [ $# -gt 0 ]; do
  if [ "$1" = -i ]; then
    echo "$2" > "$log.keypath"
    stat -c %a "$2" > "$log.mode"
    cp "$2" "$log.key"
  fi
  shift
done
exit "${FAKE_SSH_STATUS:-0}"
STUB
chmod +x "$bin/ssh"

# run <name> [VAR=value ...]: runs trigger.sh with the default inputs, overridden by any
# VAR=value given, leaving its output in $out and the stub's records under $log. Returns its status.
run() {
  log="$tmp/$1"
  shift
  rm -f "$log".*
  set +e
  out="$(env PATH="$bin:$PATH" SSH_LOG="$log" \
    SSH_TRIGGER_KEY="$key" SSH_TRIGGER_DESTINATION="app-deploy@192.0.2.1" \
    SSH_TRIGGER_KNOWN_HOSTS="$known" SSH_TRIGGER_KEY_NAME="APP_DEPLOY_SSH_KEY" \
    "$@" bash "$trigger" 2>&1)"
  local status=$?
  set -e
  return $status
}

if run good && [ "$(cat "$log.mode")" = 600 ] && diff -q <(printf '%s\n' "$key") "$log.key" >/dev/null \
  && ! test -e "$(cat "$log.keypath")"; then
  pass "a well-formed key is used from a private file, which is removed afterwards"
else
  fail "a well-formed key is used from a private file, which is removed afterwards: $out"
fi

if grep -qx 'StrictHostKeyChecking=yes' "$log.args" && grep -qx "UserKnownHostsFile=$known" "$log.args" \
  && grep -qx 'BatchMode=yes' "$log.args" && grep -qx 'IdentitiesOnly=yes' "$log.args" \
  && [ "$(tail -n1 "$log.args")" = "app-deploy@192.0.2.1" ] && grep -qx 22 "$log.args"; then
  pass "ssh pins the host key, never prompts, offers only this key, and sends no command"
else
  fail "ssh pins the host key, never prompts, offers only this key, and sends no command: $(tr '\n' ' ' < "$log.args")"
fi

if run port SSH_TRIGGER_PORT=2222 && grep -qx 2222 "$log.args"; then
  pass "the port is passed on"
else
  fail "the port is passed on: $out"
fi

for case in "empty:" "public:ssh-ed25519 AAAAC3Nza" "header-only:-----BEGIN $kind-----"; do
  name="${case%%:*}"
  if ! run "bad-$name" SSH_TRIGGER_KEY="${case#*:}" && grep -q "APP_DEPLOY_SSH_KEY is not an OpenSSH private key" <<<"$out" \
    && grep -q "lines, .* bytes" <<<"$out" && ! test -e "$log.args" && ! grep -q AAAAC3Nza <<<"$out"; then
    pass "a key that isn't one ($name) fails by name with its size, never its content, and ssh isn't run"
  else
    fail "a key that isn't one ($name) fails by name with its size, never its content, and ssh isn't run: $out"
  fi
done

if ! run no-known SSH_TRIGGER_KNOWN_HOSTS="$tmp/missing" && grep -q "must be pinned" <<<"$out" && ! test -e "$log.args"; then
  pass "a missing known_hosts file fails before connecting"
else
  fail "a missing known_hosts file fails before connecting: $out"
fi

if ! run bad-dest SSH_TRIGGER_DESTINATION="192.0.2.1; rm -rf /" && grep -q "is not user@host" <<<"$out" && ! test -e "$log.args"; then
  pass "a destination that isn't user@host is refused"
else
  fail "a destination that isn't user@host is refused: $out"
fi

if run argument SSH_TRIGGER_ARGUMENT=42 && [ "$(tail -n1 "$log.args")" = 42 ] \
  && [ "$(tail -n2 "$log.args" | head -n1)" = "app-deploy@192.0.2.1" ]; then
  pass "an argument is sent as the one word after the destination"
else
  fail "an argument is sent as the one word after the destination: $(tr '\n' ' ' < "$log.args")"
fi

# shellcheck disable=SC2016 # the literal text is the point: nothing may expand it
for bad in "42; rm -rf /" "a b" '$(id)' "-oProxyCommand=x" "$(printf 'a%.0s' {1..129})"; do
  if ! run bad-argument SSH_TRIGGER_ARGUMENT="$bad" && grep -q "argument is not one word" <<<"$out" \
    && ! test -e "$log.args"; then
    pass "an argument that isn't one plain word is refused before connecting (${bad:0:20})"
  else
    fail "an argument that isn't one plain word is refused before connecting (${bad:0:20}): $out"
  fi
done

if ! run bad-port SSH_TRIGGER_PORT=70000 && grep -q "not a port" <<<"$out"; then
  pass "a port out of range is refused"
else
  fail "a port out of range is refused: $out"
fi

status=0
run ssh-fails FAKE_SSH_STATUS=3 || status=$?
if [ "$status" = 3 ] && ! test -e "$(cat "$log.keypath")"; then
  pass "ssh's failure is the step's failure, and the key file is still removed"
else
  fail "ssh's failure is the step's failure, and the key file is still removed (status $status): $out"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
