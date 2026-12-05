# actions

Small, generic composite actions for Forgejo Actions (and GitHub Actions), released together
under one version. Each action does one job and assumes nothing about the repository calling it.

| Action | What |
| --- | --- |
| [`secret-scan`](secret-scan/action.yml) | Scan a repository's whole history with a pinned TruffleHog, and fail when it finds a live secret |
| [`release`](release/action.yml) | Treat the version in a file as the release: check each change against it, and tag it once on merge |
| [`setup-pnpm`](setup-pnpm/action.yml) | Set up Node and the pnpm `package.json` pins, restore the pnpm store from cache, and install the lockfile |
| [`superseded`](superseded/action.yml) | Say whether a pull request has moved on from the commit under test, so a run nobody will merge can skip its work |
| [`ssh-trigger`](ssh-trigger/action.yml) | Connect once to a pinned host with a key, sending no command, for a server-side forced command such as a deploy |
| [`setup-docker-cli`](setup-docker-cli/action.yml) | Install a pinned Docker CLI and buildx from checksum-verified downloads, cached between jobs |

## Using an action

Reference it by full URL at a release tag:

```yaml
jobs:
  secret-scan:
    runs-on: docker
    timeout-minutes: 15
    steps:
      - uses: https://data.forgejo.org/actions/checkout@v7
        with:
          fetch-depth: 0   # secret-scan refuses a shallow clone
      - uses: https://github.com/pjrobot/actions/secret-scan@v0.1.0
```

Pin an exact tag, not a branch. Renovate's github-actions manager sees new tags and opens the
bump PRs.

### `setup-pnpm`

For any job that needs a pnpm project's dependencies. It replaces the setup-node, corepack,
store-path, cache and install steps a job otherwise repeats.

```yaml
      - uses: https://data.forgejo.org/actions/checkout@v7
      - uses: https://github.com/pjrobot/actions/setup-pnpm@v0.5.0
      - run: pnpm lint
```

| Input | Default | |
| --- | --- | --- |
| `working-directory` | `.` | Directory holding `package.json`, `pnpm-lock.yaml` and the Node version file |
| `node-version-file` | `.node-version` | Node version file, relative to `working-directory` |
| `install` | `"true"` | `"false"` stops after setup, for a job that installs its own way |
| `store-dir` | `""` | Directory that keeps the pnpm store between jobs, in place of the cache action |

Node comes from the version file through `actions/setup-node`. pnpm comes from corepack, which
reads `package.json`'s `packageManager`; the action refuses a project without an exact
`pnpm@x.y.z` pin there, and fails if corepack hands it a different pnpm, so the lockfile is
always read by the pnpm that wrote it. The pnpm store is restored and saved with
`actions/cache`, keyed on the lockfile's hash, and the output `store-path` names it.

Each new lockfile hash saves another full copy of the store, so a repository whose lockfile
changes often (dependency update branches, say) fills a cache server quickly. On a runner that
mounts a persistent directory into every job, set `store-dir` to a path on it instead: pnpm
keeps one store there for every lockfile, adding only the packages it hasn't seen, and the
cache action is skipped. The path must be absolute; it is created if missing. pnpm copies
packages from it rather than hard-linking them when it is on another filesystem, which is
still faster than downloading them.

It is the one action here that calls other actions (`setup-node`, `cache`), because those are
actions rather than commands. Their pins are in `setup-pnpm/action.yml`.

### `superseded`

For a pipeline where a newer push makes a queued pull request run pointless, and the runner is
too scarce to spend on it. A first job asks, and the jobs after it skip when the answer is yes:

```yaml
jobs:
  preflight:
    runs-on: docker
    timeout-minutes: 5
    outputs:
      superseded: ${{ steps.check.outputs.superseded }}
    steps:
      - uses: https://data.forgejo.org/actions/checkout@v7   # for the remote and its credentials
      - id: check
        uses: https://github.com/pjrobot/actions/superseded@v0.7.0

  verify:
    needs: preflight
    if: needs.preflight.outputs.superseded != 'true'
    # ...
```

| Input | Default | |
| --- | --- | --- |
| `pull-number` | the triggering pull request's | Pull request number |
| `tested-sha` | the triggering pull request's head | The commit this run tests |
| `remote` | `origin` | The remote to ask, from a checkout |

It compares `git ls-remote <remote> refs/pull/<n>/head` with the commit under test, and says
`true` only when the remote's head is positively a different commit. Outside a pull request,
or when the lookup fails or the ref is missing, it says `false`, so any doubt runs everything.
Test the output with `!= 'true'`, so a missing output runs too.

Skipping whole jobs is safe here because required checks are read from the pull request's head
commit, and that commit's own run reports them. Prefer this to `cancel-in-progress`: a
cancelled run leaves a failure on its commit, and cancelling the wrong one can kill a deploy.

### `ssh-trigger`

For a deploy, or anything else a server does when it is asked to, where the server decides what
runs. The key's `authorized_keys` entry on the server carries a `command=` (and `restrict`), so
the key can do that one thing and nothing else, and the job has nothing to inject.

```yaml
  deploy:
    needs: e2e
    if: github.event_name == 'push' && github.ref == 'refs/heads/main'
    runs-on: docker
    timeout-minutes: 20
    steps:
      - uses: https://data.forgejo.org/actions/checkout@v7   # for the known_hosts file
      - uses: https://github.com/pjrobot/actions/ssh-trigger@v0.6.0
        with:
          key: ${{ secrets.APP_DEPLOY_SSH_KEY }}
          destination: app-deploy@203.0.113.10
          known-hosts: .forgejo/known-hosts
          key-name: APP_DEPLOY_SSH_KEY
```

| Input | Default | |
| --- | --- | --- |
| `key` | (required) | The OpenSSH private key, normally a secret |
| `destination` | (required) | `user@host` |
| `known-hosts` | (required) | A committed known_hosts file holding the host's key; the connection fails unless the host presents it |
| `port` | `22` | SSH port |
| `key-name` | `the SSH key` | What to call the key in an error, such as the secret's name |

A secret that resolves to the wrong value (another secret, a public key, an empty string)
makes ssh fail with `error in libcrypto`, which reads like a newline problem. So the key's
shape is checked first, and a bad one fails with the secret's name and its line and byte
counts, never its content. The key is written to a file only the user can read, removed when
the step ends; ssh runs in batch mode, offers only that key, and sends no command. Its exit
status is the step's.

### `setup-docker-cli`

For a job that talks to a Docker engine it does not run itself, such as a Docker-in-Docker
sidecar, and whose image has no `docker`. It installs only the CLI; pointing it at an engine
(`DOCKER_HOST`) is the caller's business.

```yaml
      - uses: https://github.com/pjrobot/actions/setup-docker-cli@v0.4.0
        with:
          version: 29.10.1          # renovate: datasource=docker depName=docker
          buildx-version: 0.38.2
          cache-dir: /mnt/cache/docker-cli
```

| Input | Default | |
| --- | --- | --- |
| `version` | (required) | Docker CLI version, as in download.docker.com's static builds |
| `sha256` | empty | sha256 of the static archive, for a release with no published `.sha256` file (older ones). Empty uses the published file |
| `buildx-version` | empty | buildx plugin version, without the `v`. Empty for no buildx |
| `cache-dir` | empty | Directory that keeps verified downloads between jobs. Empty keeps them for this job only |

The archive is checked against Docker's published `.sha256` (or the pinned `sha256`), and
buildx against its release's `checksums.txt`. With a `cache-dir` the downloads are kept there
as published and checked again every time they are used, so a damaged or altered file in a
shared cache is downloaded again, never run; once a version is cached, a job needs no network
for it. A download is renamed into the cache only once verified, so jobs filling it at once
are safe. `docker` goes on `PATH` for the job's later steps, and buildx into the user's CLI
plugin directory; no system directory is touched.

### `secret-scan`

TruffleHog scans every commit, not only the pushed range, so a secret added and then removed
is still found. On a repository of ordinary size the scan takes seconds, and the download
takes longer.

| Input | Default | |
| --- | --- | --- |
| `version` | the version this release pins | TruffleHog version, without the `v` |
| `results` | `verified,unknown` | Result types that fail the job: secrets verified as live, and secrets whose verification errored |
| `path` | `.` | Repository to scan |
| `baseline` | `.trufflehog-baseline` | File of reviewed findings to accept, relative to `path`. The default is used only if it exists; an empty value turns it off |

#### Accepting a reviewed finding

A finding in history can't be removed without rewriting commits, and some are harmless: a
test database URL, say, which TruffleHog tries to log in with and can't reach from the runner,
so its verification errors and counts as `unknown`. List it in a baseline instead. A failing
scan prints a line for each new finding:

```text
8f407b81cda64950fb4092183f5fd3c34427c70d0917a3cb3b71fb565c948dc8  # Postgres, server/env.test.ts
```

Review it, rotate it if it is real, and add the line to `.trufflehog-baseline` at the root of
the repo. The fingerprint is the sha256 of the detector name and the raw result, so the file
holds no secret, and the same credential in several commits is one entry. Any other finding
still fails. An entry that no longer matches anything is reported, so the file can be pruned.

For a new line in a change, a `# trufflehog:ignore` comment on the line itself is simpler.

The download is retried on a dropped connection or a server error, with an overall time limit.
It is then checked against the release's `checksums.txt`. Any failure after that is fatal:
the scan is never skipped. Runs on `amd64` and `arm64` Linux runners with `bash`, `git`,
`curl`, `tar` and `sha256sum`.

### `release`

A release is a version bump merged to the default branch. There is no release command and no
bot: the job's own token pushes the tag.

```yaml
on:
  push:
    branches: [main]
  pull_request:

jobs:
  verify:
    runs-on: docker
    steps:
      - uses: https://data.forgejo.org/actions/checkout@v7
        with:
          fetch-depth: 0   # the check compares against tags
      # ... the repository's own tests ...
      - uses: https://github.com/pjrobot/actions/release@v0.3.0
        with:
          mode: check
          shipped: |
            .
            :(exclude)tests
            :(exclude)*.md

  release:
    needs: verify
    if: github.event_name == 'push' && github.ref == 'refs/heads/main'
    runs-on: docker
    steps:
      - uses: https://data.forgejo.org/actions/checkout@v7
        with:
          fetch-depth: 0
      - uses: https://github.com/pjrobot/actions/release@v0.3.0
        with:
          mode: tag
```

`check` passes when the version's tag exists and no shipped file changed since it, or when
the version is new, not lower than the latest release, and has a `## <version>` heading in the
changelog. Otherwise it fails and says why. `tag` pushes the tag if it does not exist yet and
does nothing otherwise, so a re-run is safe. A tag is never moved.

| Input | Default | |
| --- | --- | --- |
| `mode` | required | `check` or `tag` |
| `shipped` | `.` | Git pathspecs, one per line, of the files a consumer receives. Use `:(exclude)` for what needs no bump |
| `version-file` | `VERSION` | File holding the version, like `1.2.3` |
| `changelog` | `CHANGELOG.md` | Must have a `## <version>` heading for a new version |
| `tag-prefix` | `v` | The tag is the prefix and the version. Give each package in a repository its own prefix, version file and changelog to version them separately |

Outputs: `version`, `tag`, and `release`, which is `true` when the tag is new (with `check`, a
merge would release it; with `tag`, it was just pushed). A publish step can run on
`steps.<id>.outputs.release == 'true'`.

The job's automatic token must be allowed to push tags. Run both modes on a full clone; a
shallow one is refused. Needs `bash` and `git`.

## Releasing

A release is a `VERSION` bump merged to `main`. There is no release command.

This repository releases itself with the `release` action.

1. In the PR that changes an action, bump `VERSION` following semver, and add an entry at the
   top of `CHANGELOG.md`:
   - **patch** for a fix, including a bump of a pinned tool
   - **minor** for a new action or input
   - **major** for anything a caller has to change
2. CI's `verify` job ends with the `release` action's `check`. It says what a merge would
   release, and fails if a shipped file (anything in an action's directory) changed without a
   bump.
3. On the push to `main`, the `release` job tags `v<VERSION>` if the tag does not exist yet.
   A tag is never moved or reused.

A change to tests, docs or CI needs no bump.

## Developing

```sh
bash tests/secret-scan.sh     # needs network access to download TruffleHog
bash tests/release.sh         # needs only git
```

## License

[MIT](LICENSE)
