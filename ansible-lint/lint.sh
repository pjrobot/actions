#!/usr/bin/env bash
# Lint an Ansible project with a pinned ansible-lint, without its vault password.
#
# Inputs, as environment variables (paths relative to the current directory, the repository
# root):
#   ANSIBLE_LINT_VERSION  ansible-lint version, e.g. 26.11.1 (required)
#   LINT_PYTHON           Python for the virtualenv, e.g. 3.13; empty for uv's own choice
#   LINT_DIR              directory ansible-lint runs in (default: .)
#   PYTHON_REQUIREMENTS   pip requirements file installed beside ansible-lint; empty for none
#   COLLECTIONS           ansible-galaxy requirements file; empty for none
#   VAULT_FILES           encrypted files to replace with "---", one per line; empty for none
#   GALAXY_RETRY_DELAY    seconds before the first Galaxy retry, doubling (default: 10)
#   UV                    the uv to use (default: uv on PATH)
#
# ansible-lint syntax-checks every playbook, and that loads each play's vars_files, encrypted
# ones included. CI has no vault password and should not: so the listed encrypted files are
# replaced in the checkout with an empty document, and ANSIBLE_VAULT_PASSWORD_FILE points at a
# placeholder, which overrides any vault_password_file in ansible.cfg (Ansible errors when
# that file is missing, even with nothing left to decrypt). Nothing here reads a vault value.
#
# ansible-lint goes in a virtualenv of its own, created by uv in the repository root, so a
# .python-version there picks the Python unless LINT_PYTHON names one. The pip requirements are installed into the same
# environment, so the ansible-core that lints is the one the project pins.
#
# A project with no ansible-lint config of its own is linted with the policy in policy/, beside
# this script, copied into the working directory for the run. One that has a config gets nothing
# from there, not even the yamllint half.
set -euo pipefail
shopt -s inherit_errexit

version="${ANSIBLE_LINT_VERSION:?ANSIBLE_LINT_VERSION is required}"
python="${LINT_PYTHON:-}"
lint_dir="${LINT_DIR:-.}"
requirements="${PYTHON_REQUIREMENTS:-}"
collections="${COLLECTIONS:-}"
delay="${GALAXY_RETRY_DELAY:-10}"
uv="${UV:-uv}"
job_dir="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/ansible-lint"
root="$PWD"
policy="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/policy"

if [[ ! "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "::error::version '$version' is not a release number such as 26.11.1"
  exit 1
fi
if ! command -v "$uv" > /dev/null; then
  echo "::error::uv is not on PATH; run the setup-uv action first"
  exit 1
fi

# check_path WHAT PATH KIND: refuse a path outside the repository, or one that isn't there.
check_path() {
  local what="$1" path="$2" kind="$3"
  if [[ "$path" = /* || "/$path/" = */../* ]]; then
    echo "::error::$what '$path' must be relative to the repository root, without '..'"
    exit 1
  fi
  if [ "$kind" = dir ] && [ ! -d "$path" ]; then
    echo "::error::$what '$path' is not a directory"
    exit 1
  fi
  if [ "$kind" = file ] && [ ! -f "$path" ]; then
    echo "::error::$what '$path' does not exist"
    exit 1
  fi
}

check_path working-directory "$lint_dir" dir
[ -z "$requirements" ] || check_path python-requirements "$requirements" file
[ -z "$collections" ] || check_path collections "$collections" file
vault_files=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -z "$line" ] && continue
  check_path vault-files "$line" file
  vault_files+=("$line")
done <<< "${VAULT_FILES:-}"

venv="$job_dir/venv"
mkdir -p "$job_dir"
"$uv" venv --quiet --clear ${python:+--python "$python"} "$venv"
"$uv" pip install --quiet --python "$venv" "ansible-lint==$version" \
  ${requirements:+--requirement "$requirements"}
export PATH="$venv/bin:$PATH"
ansible-lint --version

for f in ${vault_files[@]+"${vault_files[@]}"}; do
  printf -- '---\n' > "$f"
  echo "Replaced $f with an empty document"
done
password="$job_dir/vault-password"
printf 'placeholder\n' > "$password"
export ANSIBLE_VAULT_PASSWORD_FILE="$password"

cd "$lint_dir"

# Bounded retries for Galaxy, which fails transiently: three attempts, then the job fails
# rather than linting without the collections.
if [ -n "$collections" ]; then
  for attempt in 1 2 3; do
    if ansible-galaxy collection install -r "$root/$collections"; then
      break
    fi
    if [ "$attempt" = 3 ]; then
      echo "::error::ansible-galaxy failed 3 times"
      exit 1
    fi
    echo "::warning::ansible-galaxy failed (attempt $attempt/3), retrying"
    sleep $((delay * attempt))
  done
fi

# has_lint_config: whether ansible-lint would find a config, looking where it looks: in the
# working directory, then in each parent up to the repository root.
has_lint_config() {
  local dir name
  dir="$(pwd -P)"
  while :; do
    for name in .ansible-lint .ansible-lint.yml .ansible-lint.yaml \
      .config/ansible-lint.yml .config/ansible-lint.yaml; do
      [ -e "$dir/$name" ] && return 0
    done
    if [ "$dir" = "$(cd "$root" && pwd -P)" ] || [ "$dir" = / ]; then
      return 1
    fi
    dir="$(dirname "$dir")"
  done
}

# The policy is copied in rather than passed with -c, because ansible-lint takes the directory
# of its config file as the project root, and looks for the project's roles there.
copied=()
trap 'rm -f ${copied[@]+"${copied[@]}"}' EXIT
if ! has_lint_config; then
  echo "No ansible-lint config in the project: using the action's built-in policy"
  copied+=("$PWD/.ansible-lint.yaml")
  cp "$policy/ansible-lint.yaml" .ansible-lint.yaml
  if [ ! -e .yamllint ] && [ ! -e .yamllint.yaml ] && [ ! -e .yamllint.yml ]; then
    copied+=("$PWD/.yamllint.yaml")
    cp "$policy/yamllint.yaml" .yamllint.yaml
  fi
fi

ansible-lint
