# actions

Small, generic composite actions for Forgejo Actions (and GitHub Actions), released together
under one version. Each action does one job and assumes nothing about the repository calling it.

| Action | What |
| --- | --- |
| [`secret-scan`](secret-scan/action.yml) | Scan a repository's whole history with a pinned TruffleHog, and fail when it finds a live secret |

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

## Releasing

A release is a `VERSION` bump merged to `main`. There is no release command.

1. In the PR that changes an action, bump `VERSION` following semver, and add an entry at the
   top of `CHANGELOG.md`:
   - **patch** for a fix, including a bump of a pinned tool
   - **minor** for a new action or input
   - **major** for anything a caller has to change
2. CI's `verify` job ends with `scripts/release.sh check`. It says what a merge would release,
   and fails if a shipped file (anything in a directory with an `action.yml`) changed without a
   bump.
3. On the push to `main`, the `release` job tags `v<VERSION>` if the tag does not exist yet.
   A tag is never moved or reused.

A change to tests, docs or CI needs no bump.

## Developing

```sh
bash tests/secret-scan.sh     # needs network access to download TruffleHog
scripts/release.sh check      # what a merge would release
```

## License

[MIT](LICENSE)
