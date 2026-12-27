# 0068. The release commit lands on main before CI and the build

- Status: Accepted
- Issue: #1388

## Context

A release made its commit (version, notes) locally, waited for CI on the commit before it, reviewed notes, built and
notarized for up to an hour, then pushed `main` and the tag together. That push needed `main` to be exactly where the
release started: any commit landing meanwhile threw the finished build away. The merge queue (ADR 0061) lands work from
several sessions at any time. `main` is linear (squash and rebase only), Mac and iOS can share one release commit
(#1245), and the release commit consumes the pending notes, so it has to reach `main`.

## Decision

Quick gates, the notes review, then the release commit goes to `main` at once. CI, the build and notarization run on
that commit while `main` moves freely; the tag is pushed last, once the build is verified, and only then is anything
published. A release commit rejected because `main` moved is dropped and made again on the new `main`, gates included.
Notes that landed during the review are still pending then, which stops the run: nothing ships unlisted. CI runs on a
temporary branch `release-ci/<app>-<version>` at the commit, since GitHub dispatches on a branch or tag, never a commit,
and a run on `main` could be cancelled by the nightly.

A failure after the landing leaves the commit on `main` without a tag. The same command resumes it, on that commit or on
a newer one of `main` holding the fix, with no second release commit.

Rejected: a merge commit (`main` is linear); tagging the built commit off `main` and rebasing a copy onto it (two release
commits per release, tags outside `main`); holding landings during a release (everyone waits for one Mac); tagging before
the build (scripts read a tag as a release that exists; a failed build would leave a false one).

## Consequences

- `main` can hold a `chore: release` commit that never shipped, and notes of a version not out yet: a website deployed
  by hand in between shows them early.
- A tag, not the release commit, says a version was built. Tooling reads "landed, not tagged" from HEAD's
  `MARKETING_VERSION` and that version's committed notes.
- Every release waits for its own CI run: a green nightly of the commit before it no longer counts.
- A promotion (ADR 0041) is unchanged: nothing is built, so its notes commit and tag are still pushed together.
