# Changelog

Releases of this repository, newest first. A release is a tag, `v<version>`, and covers every
action in it.

## 0.1.0

- `secret-scan`: scan a repository's whole history with a pinned TruffleHog (3.100.0). The
  download is retried on transient failures and checked against the release's checksums, and
  a shallow clone is refused.
