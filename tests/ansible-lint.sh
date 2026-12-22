#!/usr/bin/env bash
# Tests for ansible-lint/lint.sh, with a fake uv.
#
#   bash tests/ansible-lint.sh
#
# No network and no Ansible: the fake uv's virtualenv holds an ansible-galaxy that can be made
# to fail a set number of times, and an ansible-lint that records what it was run with. The
# real thing runs in CI, on tests/fixtures/ansible-project.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
lint="$here/../ansible-lint/lint.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

failures=0
pass() { echo "ok   - $1"; }
fail() { echo "FAIL - $1"; failures=$((failures + 1)); }

# The fake uv: `uv venv DIR` makes DIR/bin with the two fakes; `uv pip install` logs its
# arguments. Everything the fakes see goes to $RECORD.
mkdir -p "$tmp/bin"
cat > "$tmp/bin/uv" <<'FAKE'
#!/usr/bin/env bash
set -euo pipefail
echo "$*" >> "${0%/*}/../uv-args"
case "$1" in
  venv)
    dir="${*: -1}"
    mkdir -p "$dir/bin"
    cat > "$dir/bin/ansible-galaxy" <<'G'
#!/usr/bin/env bash
n=$(( $(cat "$RECORD.galaxy" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$RECORD.galaxy"
echo "galaxy $* in $PWD" >> "$RECORD"
[ "$n" -gt "${GALAXY_FAILS:-0}" ]
G
    cat > "$dir/bin/ansible-lint" <<'L'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "ansible-lint fake"; exit 0; fi
{
  echo "lint in $PWD"
  echo "args $*"
  for f in .ansible-lint.yaml .yamllint.yaml; do
    [ ! -e "$f" ] || echo "config $f $(cksum < "$f")"
  done
  echo "password $(cat "$ANSIBLE_VAULT_PASSWORD_FILE")"
} >> "$RECORD"
exit "${LINT_EXIT:-0}"
L
    chmod +x "$dir/bin/ansible-galaxy" "$dir/bin/ansible-lint"
    ;;
  pip) echo "pip ${*:2}" >> "$RECORD" ;;
  *) exit 2 ;;
esac
FAKE
chmod +x "$tmp/bin/uv"

# A project: ansible/ with a config, a collections file, a vault and a pip requirements file.
# With LINT_CONFIG or YAMLLINT_CONFIG set, it also has a config file at that path.
make_repo() {
  repo="$tmp/repo-$1"
  local config
  mkdir -p "$repo/ansible/group_vars"
  printf '%s\n' "\$ANSIBLE_VAULT;1.1;AES256" 3131 > "$repo/ansible/group_vars/vault.yml"
  printf 'collections: []\n' > "$repo/ansible/requirements.yml"
  printf 'ansible-core>=2.22,<2.23\n' > "$repo/requirements.txt"
  for config in ${LINT_CONFIG:-} ${YAMLLINT_CONFIG:-}; do
    mkdir -p "$(dirname "$repo/$config")"
    printf -- '---\n' > "$repo/$config"
  done
}

# run NAME [VAR=VALUE...]: run lint.sh in a fresh repo with the given inputs. Leaves $repo and
# $record set, and logs to $tmp/NAME.log.
run() {
  local name="$1"
  shift
  make_repo "$name"
  record="$tmp/$name.record"
  mkdir -p "$tmp/runner-$name"
  (cd "$repo" && env PATH="$tmp/bin:$PATH" RUNNER_TEMP="$tmp/runner-$name" RECORD="$record" \
    GALAXY_RETRY_DELAY=0 ANSIBLE_LINT_VERSION=1.2.3 "$@" bash "$lint") > "$tmp/$name.log" 2>&1
}

full=(LINT_DIR=ansible PYTHON_REQUIREMENTS=requirements.txt COLLECTIONS=ansible/requirements.yml
  "VAULT_FILES=ansible/group_vars/vault.yml")

# 1. The pinned ansible-lint and the project's requirements go in one venv; the vault is
# replaced; galaxy and lint run in the working directory with a placeholder password.
if run full "${full[@]}" &&
  grep -qx "pip install --quiet --python $tmp/runner-full/ansible-lint/venv ansible-lint==1.2.3 --requirement requirements.txt" "$record" &&
  [ "$(cat "$repo/ansible/group_vars/vault.yml")" = "---" ] &&
  grep -qx "galaxy collection install -r $repo/ansible/requirements.yml in $repo/ansible" "$record" &&
  grep -qx "lint in $repo/ansible" "$record" && grep -qx "password placeholder" "$record"; then
  pass "installs the pin and requirements, empties the vault, and lints in the working directory"
else
  fail "installs the pin and requirements, empties the vault, and lints in the working directory"
  cat "$tmp/full.log" "$record" 2>/dev/null
fi

# 2. With no optional inputs it installs only ansible-lint, skips Galaxy, and lints the root,
# still with the placeholder password in place.
if run bare && grep -qx "pip install --quiet --python $tmp/runner-bare/ansible-lint/venv ansible-lint==1.2.3" "$record" &&
  ! grep -q "^galaxy" "$record" && grep -qx "lint in $repo" "$record" &&
  grep -qx "password placeholder" "$record"; then
  pass "with no optional inputs it lints the root with only ansible-lint installed"
else
  fail "with no optional inputs it lints the root with only ansible-lint installed"
  cat "$tmp/bare.log" "$record" 2>/dev/null
fi

# 3. Galaxy failing twice is retried, and the lint still runs.
if run flaky "${full[@]}" GALAXY_FAILS=2 && [ "$(grep -c '^galaxy' "$record")" = 3 ] &&
  [ "$(grep -c 'ansible-galaxy failed (attempt' "$tmp/flaky.log")" = 2 ] &&
  grep -q "^lint in" "$record"; then
  pass "Galaxy is retried, and a third success is enough"
else
  fail "Galaxy is retried, and a third success is enough"; cat "$tmp/flaky.log" "$record" 2>/dev/null
fi

# 4. Galaxy failing three times fails the job without linting.
if run down "${full[@]}" GALAXY_FAILS=3; then
  fail "Galaxy failing three times fails the job"; cat "$tmp/down.log"
elif grep -q "failed 3 times" "$tmp/down.log" && ! grep -q "^lint in" "$record"; then
  pass "Galaxy failing three times fails the job, and nothing is linted"
else
  fail "Galaxy failing three times fails the job, and nothing is linted"; cat "$tmp/down.log"
fi

# 5. A lint failure is the job's failure.
if run findings "${full[@]}" LINT_EXIT=2; then
  fail "a lint failure fails the job"; cat "$tmp/findings.log"
else
  pass "a lint failure fails the job"
fi

# 6. A vault file that isn't there is refused before anything is installed, so a typo can't
# leave the real vault unreplaced.
if run typo "${full[@]}" "VAULT_FILES=ansible/group_vars/vualt.yml"; then
  fail "a missing vault file is refused"; cat "$tmp/typo.log"
elif grep -q "vualt.yml' does not exist" "$tmp/typo.log" && [ ! -e "$record" ]; then
  pass "a missing vault file is refused before anything is installed"
else
  fail "a missing vault file is refused before anything is installed"; cat "$tmp/typo.log"
fi

# 7. Several vault files, one per line with stray spaces and blank lines, are all replaced.
vaults=$'\n  ansible/group_vars/vault.yml  \n\nansible/other.yml\n'
make_repo multi
printf '%s\n' "\$ANSIBLE_VAULT;1.1;AES256" 3232 > "$repo/ansible/other.yml"
record="$tmp/multi.record"
mkdir -p "$tmp/runner-multi"
if (cd "$repo" && env PATH="$tmp/bin:$PATH" RUNNER_TEMP="$tmp/runner-multi" RECORD="$record" \
  ANSIBLE_LINT_VERSION=1.2.3 VAULT_FILES="$vaults" bash "$lint") > "$tmp/multi.log" 2>&1 &&
  [ "$(cat "$repo/ansible/group_vars/vault.yml")" = "---" ] && [ "$(cat "$repo/ansible/other.yml")" = "---" ]; then
  pass "every listed vault file is replaced"
else
  fail "every listed vault file is replaced"; cat "$tmp/multi.log"
fi

# 8. A Python named in the inputs is the one the virtualenv is made with.
if run python LINT_PYTHON=3.13 && grep -q -- "venv --quiet --clear --python 3.13 " "$tmp/uv-args"; then
  pass "a python-version input is passed to uv venv"
else
  fail "a python-version input is passed to uv venv"; cat "$tmp/python.log"
fi

# 9. A second run in the same job (another Ansible directory, say) replaces the virtualenv.
mkdir -p "$tmp/runner-twice"
make_repo twice
record="$tmp/twice.record"
if (cd "$repo" && for _ in 1 2; do
  env PATH="$tmp/bin:$PATH" RUNNER_TEMP="$tmp/runner-twice" RECORD="$record" \
    ANSIBLE_LINT_VERSION=1.2.3 bash "$lint" || exit 1
done) > "$tmp/twice.log" 2>&1 && grep -q -- "venv --quiet --clear" "$tmp/uv-args" &&
  [ "$(grep -c '^lint in' "$record")" = 2 ]; then
  pass "a second run in the same job replaces the virtualenv"
else
  fail "a second run in the same job replaces the virtualenv"; cat "$tmp/twice.log"
fi

# 10. Paths outside the repository, a malformed version, and a missing uv are refused.
bad=0
run abs "${full[@]}" "VAULT_FILES=/etc/passwd" && bad=1
grep -q "must be relative" "$tmp/abs.log" || bad=1
run up "${full[@]}" "LINT_DIR=ansible/../.." && bad=1
grep -q "must be relative" "$tmp/up.log" || bad=1
run version "${full[@]}" ANSIBLE_LINT_VERSION=latest && bad=1
grep -q "not a release number" "$tmp/version.log" || bad=1
run nouv "${full[@]}" UV=/nonexistent/uv && bad=1
grep -q "run the setup-uv action first" "$tmp/nouv.log" || bad=1
if [ "$bad" = 0 ]; then
  pass "paths outside the repository, a malformed version and a missing uv are refused"
else
  fail "paths outside the repository, a malformed version and a missing uv are refused"
  cat "$tmp/abs.log" "$tmp/up.log" "$tmp/version.log" "$tmp/nouv.log"
fi

# 11. A project with no config is linted with the built-in policy, both halves of it.
policy="$(cd "$here/../ansible-lint" && pwd)/policy"
if run nopolicy "${full[@]}" && [ -f "$policy/ansible-lint.yaml" ] && [ -f "$policy/yamllint.yaml" ] &&
  grep -qx "args " "$record" &&
  grep -qx "config .ansible-lint.yaml $(cksum < "$policy/ansible-lint.yaml")" "$record" &&
  grep -qx "config .yamllint.yaml $(cksum < "$policy/yamllint.yaml")" "$record" &&
  [ ! -e "$repo/ansible/.ansible-lint.yaml" ] && [ ! -e "$repo/ansible/.yamllint.yaml" ]; then
  pass "a project with no config gets the built-in policy, in its own directory, for the run"
else
  fail "a project with no config gets the built-in policy"; cat "$tmp/nopolicy.log" "$record"
fi

# 12. A config anywhere ansible-lint would look for it keeps the built-in policy out entirely.
bad=0
n=0
for config in ansible/.ansible-lint ansible/.ansible-lint.yml ansible/.ansible-lint.yaml \
  ansible/.config/ansible-lint.yml .ansible-lint .config/ansible-lint.yaml; do
  n=$((n + 1))
  LINT_CONFIG="$config" run "own$n" "${full[@]}" || bad=1
  if grep -qF "$(cksum < "$policy/ansible-lint.yaml")" "$record" ||
    grep -q "^config .yamllint.yaml" "$record" || [ ! -e "$repo/$config" ]; then
    bad=1; echo "$config:"; cat "$record"
  fi
done
if [ "$bad" = 0 ]; then
  pass "a project's own config replaces the built-in policy"
else
  fail "a project's own config replaces the built-in policy"
fi

# 13. A project with only a yamllint config keeps it, and gets the ansible-lint half.
if YAMLLINT_CONFIG=ansible/.yamllint.yaml run yamllint "${full[@]}" &&
  grep -qx "config .ansible-lint.yaml $(cksum < "$policy/ansible-lint.yaml")" "$record" &&
  ! grep -qF "$(cksum < "$policy/yamllint.yaml")" "$record" && [ -e "$repo/ansible/.yamllint.yaml" ]; then
  pass "a project's own yamllint config is kept"
else
  fail "a project's own yamllint config is kept"; cat "$tmp/yamllint.log" "$record"
fi

if [ "$failures" -gt 0 ]; then
  echo "$failures failed"
  exit 1
fi
echo "all passed"
