# CI and GitHub workflows

## ci.yml (#1143)
- Triggers: `pull_request`, `main` nightly 03:00 UTC (skipped when main is unchanged since the last green `test`), manual dispatch. A `gate` job skips everything while the repo is private (#313, billed 10x). Hosted `xcode-27`, newest `Xcode_27.*`.
- Jobs: `test.sh` per package (+ iOS builds, SwiftLint plugins) + `--host` + the app package resolve, one `lanes` matrix job each, `max-parallel: 4` (more queued at once get dropped unacquired). Swift Testing width 6 (overrides `test-package.sh`'s 64 for 3 cores) (#1234). Required check `test` = an aggregator passing only when every lane did.
- No shims (no queue, no hang watchdog, no #825 summary check), no global git config, no CEF (no lane needs it). One job was 60-90 min; not green yet (time-limit/real-wait flakes on the small runner).
- Runner: 3 cores, 7 GB (public repo, 2026-12-03), 1x display, Reduce Motion on, no trackpad (legacy scrollers: job sets `AppleShowScrollBars WhenScrolling` globally, #1234), ~45 GiB free (job deletes the other Xcodes and sim runtimes: test daemons read the real disk, #1149).
- Hosted tests pin what they depend on (overlay scrollers at test discovery: `OverlayScrollers`; `._accessibilityReduceMotion`; ink at a fixed scale).
- Stays local: `--mac`/`--ios` (app + simulator; not yet tried on the runner), `--ui`/`--ui-ios` (screen or VM; no nested virtualization on hosted runners), `scripts/tests/*` (most drive xcslot), `diff-coverage.sh`.
- Last step fails when a lane or app resolve changed or added a `Package.resolved` entry.

## cef-check.yml (#1144)
Mondays 06:00 UTC + dispatch with optional `pin` (try an old version); same private gate; `ubuntu-latest`, `issues: write`. `browser-host/cef-update-issue.sh` runs `fetch-cef.sh --check` (curl + jq only) and opens "Update CEF to Chromium <v>" unless an open issue has that exact title (listed, never searched: index lag). Test `tests/test-cef-check.sh`.

## dco.yml (#1189)
Every `pull_request`, job `dco`: `dco-check.sh <base> <head>` (no-merge commits need a `Signed-off-by` matching the author; GitHub App bots exempt). Repo settings: `github-settings.sh` (`docs/internals/github.md`). Tests `tests/test-dco-check.sh`, `tests/test-github-settings.sh`.

## release-note.yml (#1237)
Every `pull_request`, job `release-note`; also run by `/ptr:done`. `release-notes/check.sh [--base <ref>]` (path -> platform map in its header): shipped code changed vs the merge-base needs an added `release-notes/next/*.txt` line listing each platform (no list = all); skip with `NO_RELEASE_NOTE=1` or a `No-Release-Note: <reason>` trailer. Test `tests/test-release-notes.sh`.

## Dependencies (#1216)
Bump procedure: edit the pin(s); `swift package resolve --package-path <dir>` in every package/tool resolving it (dependents too: UI's pins reach the apps); `xcodebuild -resolvePackageDependencies` for both app projects (`-scheme Percolator`, `PercolatorCompanion`) and the workspace (`-scheme Percolator`); commit every changed resolved file.
