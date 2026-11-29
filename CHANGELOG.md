# Changelog

Releases of this repository, newest first. A release is a tag, `v<version>`, and covers every
action in it.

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
