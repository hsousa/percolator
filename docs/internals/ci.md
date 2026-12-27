# CI and GitHub workflows

## ci.yml (#1143)
- Triggers: `pull_request`, `main` nightly 03:17 UTC (off the hour: on-the-hour schedules started 6-19 h late, into busy hours; skipped when main is unchanged since the last green `test`), manual dispatch (a release dispatches it on a temporary `release-ci/<app>-<v>` branch at its commit, #1388). A `gate` job skips everything while the repo is private (#313, billed 10x). Hosted `xcode-27`, newest `Xcode_27.*`.
- Jobs: `lanes` matrix, `max-parallel: 4` (more queued at once get dropped unacquired): one job each for Core, UI, Protocol, Client (`test.sh` + iOS builds, SwiftLint plugins), and one for the short ones (Slots, ProjectFormatCheck, `--host`, the app package resolve), so fewer jobs ask the pool for a runner. Swift Testing width 6 (overrides `test-package.sh`'s 64 for 3 cores) (#1234). Required check `test` = an aggregator passing only when every lane did.
- No shims (no queue, no hang watchdog, no #825 summary check), no global git config, no CEF (no lane needs it). One job was 60-90 min; not green yet (time-limit/real-wait flakes on the small runner).
- Runner: 3 cores, 7 GB (public repo, 2026-12-03), 1x display, Reduce Motion on, no trackpad (legacy scrollers: job sets `AppleShowScrollBars WhenScrolling` globally, #1234), ~45 GiB free (job deletes the other Xcodes and sim runtimes: test daemons read the real disk, #1149).
- Hosted tests pin what they depend on (overlay scrollers at test discovery: `OverlayScrollers`; `._accessibilityReduceMotion`; ink at a fixed scale).
- Stays local: `--mac`/`--ios` (app + simulator; not yet tried on the runner), `--ui`/`--ui-ios` (screen or VM; no nested virtualization on hosted runners), `scripts/tests/*` (most drive xcslot), `diff-coverage.sh`.
- Last step fails when a lane or app resolve changed or added a `Package.resolved` entry.

## ci-retry.yml
`workflow_run` on a failed first attempt of CI: when every failed lane has zero steps and a "not acquired" annotation (the hosted pool never gave it a runner; before this, 9 of 14 nightlies), waits 10 min (episodes last up to ~30 min; later requests got runners) and runs `gh run rerun --failed` once. A lane that started and failed means no retry. API calls only, no checkout (it holds `actions: write`).

## deps-check.yml (#715, CEF since #1144, libghostty-vt since #1404)
Mondays 06:00 UTC + dispatch with optional `cef_pin` (try an old CEF version); same private gate; `ubuntu-latest`, `issues: write`. Runs `deps-check.sh --issues` (git, jq, curl, gh only): security deps one issue each (CEF via `browser-host/cef-update-issue.sh`, "Update CEF to Chromium <v>"; others "Update <Name> to <v>", an open one for an older version retitled), libghostty-vt the same way ("Update libghostty-vt to <v>": `scripts/ghostty-vt/pin` against upstream `vt-X.Y.Z` tags, a by-hand bump; a remote `binaryTarget` url is no pin), the rest one rolling "Dependencies behind" (body rewritten each run, closed when nothing is behind and nothing failed). Dependabot alerts (#1406; `pull-requests: read`; GITHUB_TOKEN gets HTTP 403 on alerts, so the listing uses secret `DEPENDABOT_ALERTS_TOKEN`: fine-grained, this repo only, "Dependabot alerts: read" only, renew before it expires; the workflow never runs on `pull_request`, so forks never see it): an open alert no open Dependabot PR title names as a word gets "Fix Dependabot alert #<n>: <package>" (Dependabot found no update path), closed once the alert is no longer open; an unlistable alert list is an error. Open issues listed, never searched (index lag); a failed listing files nothing. Tests `tests/test-deps-check.sh`, `tests/test-cef-check.sh`.

## dependabot.yml (#715)
Version updates only for the single-manifest ecosystems: `website` npm (monthly, minor+patch grouped, majors ignored) and GitHub Actions (monthly, grouped; SHA pins + version comment). Never SwiftPM (one manifest per PR breaks `PackageResolvedGuardTests`). Security-fix PRs: repo setting (`github-settings.sh`). Merge a green one in GitHub. An alert it can't fix (`security_update_not_possible`) gets an issue from `deps-check.yml`; for a transitive npm one, an exact `overrides` entry in `website/package.json` until the parent requires the fix (css-what, #1405).

## dco.yml (#1189)
Every `pull_request`, job `dco`: `dco-check.sh <base> <head>` (no-merge commits need a `Signed-off-by` matching the author; GitHub App bots exempt). Repo settings: `github-settings.sh` (`docs/internals/github.md`). Tests `tests/test-dco-check.sh`, `tests/test-github-settings.sh`.

## release-note.yml (#1237)
Every `pull_request`, job `release-note`; also run by `/ptr:done`. `release-notes/check.sh [--base <ref>]` (path -> platform map in its header): shipped code changed vs the merge-base needs an added `release-notes/next/*.txt` line listing each platform (no list = all); skip with `NO_RELEASE_NOTE=1` or a `No-Release-Note: <reason>` trailer. Test `tests/test-release-notes.sh`.

## docs.yml (#1413)
Every `pull_request`, job `docs` (not a required check: `main` gets direct pushes, so `/ptr:done` is the real gate). `docs/check.sh [--base <ref>]`: code a docs page `covers` changed vs the merge-base without that page changing fails (a `No-Docs-Update: <reason>` trailer waives its own commit's paths); a covers pattern matching no file always fails. Test `tests/test-docs.sh`.

## Dependencies (#1216, policy #715)
- Bump: `scripts/deps-bump.sh <identity> <version>` (every `exact:` pin + app requirement, then `swift package resolve` per package/tool resolving it, `xcodebuild -resolvePackageDependencies` per app project and the workspace); commit every file it lists. CEF: `browser-host/fetch-cef.sh --bump`, then the steps in its issue. libghostty-vt: `docs/internals/ghostty-vt.md`. By hand: the same edits and resolves.
- Policy: security-relevant (CEF, Sparkle, SwiftTerm: `security` in `deps-check.sh`) bumped within a week of their issue; the rest batched from the rolling issue at most monthly; majors (first number, or second on 0.x) get their own issue when picked up. A pin kept back on purpose goes in `held` in `deps-check.sh` with its issue (the #92 grammars), never filed. `deps-check.sh` without args = the report, locally.
- Re-check on a bump: SwiftTerm `TerminalFontApplyTests` (`ui.md`); xcode-project-format: `scripts/test.sh ProjectFormatCheck` (ADR 0011); tree-sitter grammars + SwiftTreeSitter: PercolatorUI `CodeHighlighterTests` (grammar ABI follows tree-sitter core); CEF: its issue's browser checks; Sparkle: an update from the previous release (`docs/releasing.md` Deltas).
