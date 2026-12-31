# Changelog

Releases of this repository, newest first. A release is a tag, `v<version>`, and covers every
action in it.

## 0.15.0

- `setup-pnpm`: installs the pinned pnpm from npm instead of through corepack, on every Node
  version. The `corepack-version` input, added in 0.14.0, is gone. A job that relied on this
  action to enable corepack for something other than pnpm now has to do that itself.

## 0.14.0

- `setup-pnpm`: works with Node 25 and later, which don't include corepack. When there is none, it
  installs the version in the new `corepack-version` input from npm. With Node 24 nothing changes.

## 0.13.1

- `secret-scan`: the default TruffleHog is 3.101.0 (was 3.100.2). Inputs and outputs are unchanged.

## 0.13.0

- `setup-sops`: new. Installs a pinned sops from a download checked against its release's
  checksums, with bounded retries and an optional cache.
- `setup-uv`: the `cache-dir` description now says when not to use one. Behaviour is unchanged.

## 0.12.1

- `ansible-lint`: the built-in policy is copied into the working directory for the run instead of
  passed with `-c`. ansible-lint takes its config file's directory as the project root, so with
  0.12.0 it didn't find the project's own roles where Ansible ignored `ansible.cfg`, as it does
  in a world-writable checkout.

## 0.12.0

- `ansible-lint`: a project with no ansible-lint config of its own is now linted with a built-in
  policy, `ansible-lint/policy/`, so several projects can share one without each holding a copy.
  Before, such a project got ansible-lint's defaults. A project with its own config is unaffected.

## 0.11.2

- `setup-uv`: the default uv is 0.14.0 (was 0.13.15). Inputs and outputs are unchanged.

## 0.11.1

- `secret-scan`: the default TruffleHog is 3.100.2 (was 3.100.1). Inputs and outputs are unchanged.

## 0.11.0

- `ssh-trigger`: new input `argument`. One word (letters, digits, `.`, `_`, `/`, `-`, at most
  128 characters) sent for the forced command to read as `SSH_ORIGINAL_COMMAND`, such as a
  pull request number. Anything else fails before connecting. Empty by default, so existing
  callers still send nothing.

## 0.10.0

- `superseded`: new input `push`. With `push: "true"`, a run outside a pull request is checked
  against its branch's head on the remote (`refs/heads/<name>`, from the new input `ref`), so
  a push that a newer push has replaced can skip its work too. Off by default, so existing
  callers are unchanged. `tested-sha` now defaults to the run's commit outside a pull request.
- `superseded`: the remote's answer is matched to the exact ref. Before, `git ls-remote`'s
  suffix matching meant a branch whose name ended in `refs/pull/<n>/head` could make an
  unchanged pull request look superseded.

## 0.9.1

- `setup-uv`: the default uv is 0.13.15 (was 0.13.14). Inputs and outputs are unchanged.

## 0.9.0

- `setup-uv`: new. Installs a pinned uv and uvx from a download checked against uv's published
  `.sha256`, with bounded retries, keeping it in an optional cache directory.
- `ansible-lint`: new. Lints an Ansible project with a pinned ansible-lint (26.11.1), installed
  with the project's own pip requirements into a virtualenv of its own. It replaces the listed
  encrypted vault files with empty ones and points `ANSIBLE_VAULT_PASSWORD_FILE` at a
  placeholder, so no vault password is needed, and installs Galaxy collections with three
  attempts. Its Python comes from `python-version`, or the repository's `.python-version`, and
  uv downloads it if the runner has none. Needs `setup-uv` first.

## 0.8.1

- `setup-pnpm`: the store is cached with `actions/cache` v6 (was v4). Inputs, outputs and cache
  keys are unchanged.

## 0.8.0

- `setup-pnpm`: new input `store-dir`. When set, pnpm keeps its store in that directory (created
  if missing, and refused unless absolute) and the cache action is skipped, so every lockfile
  shares one store rather than each saving a full copy to the cache. `store-path` names the
  store inside it. Without it, nothing changes.

## 0.7.0

- `superseded`: new. Says whether a pull request has moved on from the commit a run is
  testing, by asking the remote for `refs/pull/<n>/head`, so the jobs after it can be skipped.
  Outside a pull request, or when the lookup fails or the ref is missing, it answers `false`,
  so the caller runs everything.

## 0.6.0

- `ssh-trigger`: new. Connects once with a private key to a host whose key is pinned in a
  committed known_hosts file, sending no command, so a forced command on the server does the
  work (a deploy, say). It checks the key's shape first and, if the value isn't an OpenSSH
  private key, fails naming the secret with its line and byte counts, never its content. The
  key lives in a file only the user can read, removed on exit.

## 0.5.0

- `setup-pnpm`: new. Sets up Node from a version file, enables the pnpm that `package.json`'s
  `packageManager` pins (through corepack, refusing a missing or inexact pin), restores and
  saves the pnpm store with the cache action, and runs `pnpm install --frozen-lockfile`
  unless `install: "false"`. Output: `store-path`.

## 0.4.0

- `setup-docker-cli`: new. Installs a pinned Docker CLI, and optionally the buildx plugin,
  from checksum-verified downloads, putting `docker` on `PATH` for later steps. Given a
  `cache-dir` that outlives the job, it keeps the downloads there and needs no network once a
  version is cached; every cached file is checked again each time it is used.

## 0.3.1

- `secret-scan`: TruffleHog 3.100.1.

## 0.3.0

- `release`: new. The version in a file is the release. `check` says what a merge would
  release, and fails when shipped files (git pathspecs) changed without a version bump, when
  the version is lower than the latest release, or when a new version has no changelog entry.
  `tag` pushes the tag once. A tag prefix lets several packages in one repository have their
  own versions. This repository now releases itself with it.

## 0.2.0

- `secret-scan`: a baseline of reviewed findings. A committed `.trufflehog-baseline` (or the
  file the new `baseline` input names) lists fingerprints to accept; any other finding still
  fails. A failing scan prints each new finding's location and the line that would accept it.
  For history that can't be rewritten, such as test credentials TruffleHog can't verify from
  the runner.

## 0.1.0

- `secret-scan`: scan a repository's whole history with a pinned TruffleHog (3.100.0). The
  download is retried on transient failures and checked against the release's checksums, and
  a shallow clone is refused.
