#!/usr/bin/env bash
# Connect once to a host with a private key, so that a forced command on the server does the
# work. By default nothing is sent; one word can be, for a forced command that takes one. The key goes to a file only this user can read, and is removed on
# exit; its content is never printed.
#
# Inputs, as environment variables:
#   SSH_TRIGGER_KEY          OpenSSH private key (required)
#   SSH_TRIGGER_DESTINATION  user@host (required)
#   SSH_TRIGGER_KNOWN_HOSTS  known_hosts file pinning the host's key (required)
#   SSH_TRIGGER_PORT         port (default 22)
#   SSH_TRIGGER_KEY_NAME     what to call the key in errors (default "the SSH key")
#   SSH_TRIGGER_ARGUMENT     one word for the forced command to read (default none)
#
# Why the shape check: a secret that resolves to the wrong value (a different secret, a
# public key, an empty string) makes ssh fail with "error in libcrypto", which reads like a
# newline problem. Saying what the value looks like (lines and bytes, never the content) turns
# that into an obvious "re-enter the secret".
set -euo pipefail
shopt -s inherit_errexit

key_name="${SSH_TRIGGER_KEY_NAME:-the SSH key}"
destination="${SSH_TRIGGER_DESTINATION:-}"
known_hosts="${SSH_TRIGGER_KNOWN_HOSTS:-}"
port="${SSH_TRIGGER_PORT:-22}"
argument="${SSH_TRIGGER_ARGUMENT:-}"

if [[ ! "$destination" =~ ^[a-z_][a-z0-9_.-]*@[A-Za-z0-9.:-]+$ ]]; then
  echo "::error::destination '$destination' is not user@host"
  exit 1
fi
if [[ ! "$port" =~ ^[0-9]+$ ]] || [ "$port" -lt 1 ] || [ "$port" -gt 65535 ]; then
  echo "::error::port '$port' is not a port number"
  exit 1
fi
# One plain word. With a forced command the server never runs what the client sends; it only
# sees it, as SSH_ORIGINAL_COMMAND. Keeping it to these characters means a server whose key
# entry has lost its command= still gets nothing a shell would act on.
if [ -n "$argument" ] && [[ ! "$argument" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]{0,127}$ ]]; then
  echo "::error::argument is not one word of letters, digits, '.', '_', '/' and '-' (at most 128)"
  exit 1
fi
if [ ! -s "$known_hosts" ]; then
  echo "::error::known-hosts file '$known_hosts' is missing or empty; the host's key must be pinned"
  exit 1
fi

umask 077
key_file="$(mktemp)"
trap 'rm -f "$key_file"' EXIT
printf '%s\n' "${SSH_TRIGGER_KEY:-}" > "$key_file"

# The markers are built from a variable so that this file holds no literal key armour for a
# secret scanner to match.
kind="OPENSSH PRIVATE KEY"
if ! head -n1 "$key_file" | grep -qx -- "-----BEGIN $kind-----" \
  || ! grep -qx -- "-----END $kind-----" "$key_file"; then
  echo "::error::$key_name is not an OpenSSH private key" \
    "($(wc -l < "$key_file") lines, $(wc -c < "$key_file") bytes); re-enter the secret"
  exit 1
fi

# No command of ours: the server's authorized_keys entry forces one, and at most the one word
# above goes with it. BatchMode stops ssh waiting for a passphrase or password that will never
# come; IdentitiesOnly stops it offering other keys.
ssh -i "$key_file" \
  -p "$port" \
  -o BatchMode=yes \
  -o IdentitiesOnly=yes \
  -o StrictHostKeyChecking=yes \
  -o UserKnownHostsFile="$known_hosts" \
  "$destination" ${argument:+"$argument"}
