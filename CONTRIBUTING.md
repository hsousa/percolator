# Contributing

Percolator is maintained by one person. Issues and pull requests are welcome; triage is best effort with no response-time promise, and a PR may be declined without a long explanation.

## Before you start

Open an issue first for anything beyond a small fix, so we agree on the approach before you write code. Read `AGENTS.md` (the architecture rules and invariants; it is dense because agents read it too) and the ADRs in `docs/adr`.

## Workflow

- Build and test with `scripts/build.sh` and `scripts/test.sh` (see the README). A PR must pass `scripts/test.sh` and build with zero warnings.
- Tests use Swift Testing. Add a test in the lowest package that can host it; bug fixes come with a regression test.
- Commit messages: `type: description (#issue)` with type one of `feat`, `fix`, `chore`, `refactor`, `test`, `docs`, `build`. Pull requests are squash-merged with the PR title as the commit subject, so give the PR a title in that format.
- Workflow runs on pull requests from forks wait for a maintainer's approval before they start.
- Wire changes bump `ProtocolVersion.current`; persisted fields are optional. Details in `AGENTS.md`.

## Sign-off (DCO)

Every commit needs a `Signed-off-by: Your Name <you@example.com>` line (`git commit -s`), certifying the [Developer Certificate of Origin](https://developercertificate.org/). There is no CLA; your contribution is licensed under the project's MIT licence.

## Release notes

A change to app code (the apps, the daemon and helpers, the shared packages; not tests or docs) adds a release note for each platform it ships on: `scripts/release-notes/create.sh <NEW|FIXED|INTERNAL> [--platform mac|ios] "<one sentence for the person using the app>" <issue>`. The PR check `release-note` (`scripts/release-notes/check.sh`) fails without one. A change nobody using the app would notice (a refactor, test-only) skips it with a `No-Release-Note: <reason>` trailer in a commit message.

## AI-assisted contributions

Allowed. You own and must understand what you submit, and it has to meet the same bar as any other change (tests, zero warnings, the conventions above). Say so in the PR if an agent wrote most of it. Issues opened by an agent carry the `agent` label.

## Security

Report vulnerabilities privately, not as issues: see [SECURITY.md](SECURITY.md).

## Conduct

Be respectful. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
