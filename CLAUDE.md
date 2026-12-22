# CLAUDE.md

Generic composite actions, released together by tag. Read README.md first.

## Rules

- **Generic only.** An action here knows nothing about any repository that calls it: no repo
  names, hostnames, runner details or incident history. Anything that needs those belongs in
  a repo that builds on this one. This repo is public.
- **The version in `VERSION` is the release.** Bump it, with a `CHANGELOG.md` entry, in the PR
  that changes anything in an action's directory. CI tags it on merge. Never tag by hand, and
  never move a tag.
- **A Renovate PR that bumps a pin inside an action needs a version bump too.** CI's release
  check fails until it has one; push the bump to the Renovate branch.
- **Each action keeps its logic in a script beside `action.yml`,** and has a test in `tests/`
  that runs the script against throwaway repos. `action.yml` only maps inputs to environment
  variables.
  `setup-pnpm` also calls two actions (`setup-node`, `cache`) from its `action.yml`, since
  they can't be scripted; what it decides itself is still in `setup.sh`.
- **Downloads use bounded retries and a checksum check**, and a failure stays fatal.

## Commands

```sh
bash tests/secret-scan.sh
bash tests/release.sh
bash tests/setup-docker-cli.sh
bash tests/setup-pnpm.sh
bash tests/ssh-trigger.sh
bash tests/superseded.sh
bash tests/setup-uv.sh
bash tests/setup-sops.sh
bash tests/ansible-lint.sh
```
