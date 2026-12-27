---
argument-hint: "[mac|ios|all] [--beta | --promote | --no-promote] [--version <v> | mac=<v> ios=<v>] [--no-website]"
description: Release the Mac and/or iOS app phase by phase, reporting as it goes; resumes a release left mid-way.
---

# Release

Input: `$ARGUMENTS`. Flow and gates: `docs/releasing.md` (read its Making a release / iOS / Both apps / Betas sections
first).
Every `scripts/release.sh` call here is one plain command (AGENTS.md Bash rules).

**Feedback rule:** the person never goes more than ~1 minute without a status line from you while a release runs.
Long commands always run in the background; never a silent foreground call.

**Timeout rule:** every background `scripts/release.sh` call passes Bash `timeout: 7200000` (the default 30 min kills it
mid-CI). Killed anyway → run the same command again: it picks up the CI run still going for the commit. Never cancel
that run.

## 1. Plan

1. `scripts/release.sh all --status` (read-only). Each `::state <app> <version> <stage> [detail]`:
   - `pending N fragments` → releasable at `<version>`; `nothing` → skip that app. With `beta=<v>`, that version has a
     published beta (#1274).
   - `notes-waiting <file>` → an earlier run compiled notes: go to step 3.2 (open them for review).
   - `committed` (release commit on `main`, no tag yet: CI or the build is still to do), `tagged`, `built`, `pushed`,
     `drafted` → unfinished: resume with step 4's command (`all … --notes-approved` when both apps are unfinished
     (`committed promote`: add `--promote`), else `scripts/release.sh <app> --version <v>`).
     `tagged` (no verified build) is refused by the script: show its message, ask the person.
   - `released <url>` with nothing pending → nothing to do; say so and stop.
2. App: `$ARGUMENTS`'s, else both pending → offer `all` (one notes review, one release commit), else the one pending.
   Kind (`AskUserQuestion` unless `$ARGUMENTS` says): a **beta** (`--beta`: `<v>-beta.K` to opted-in Macs and the
   TestFlight `Beta` group) or the **final**. A final whose version has a beta (`beta=<v>`) also asks: **promote**
   (`--promote`: ship that beta's build, notes = only the fragments present at it) or a **new build** (`--no-promote`).
   The script refuses a final with betas without one of them. Pass the chosen flag on every call below. `all --promote`
   needs a `beta=` for each app it releases; promoting one app only: release the apps one at a time.
3. Docs refresh (finals only; a beta skips it): the release deploys the website, so the user docs
   (`website/src/content/docs/docs/`) must describe what ships. For each non-`INTERNAL` line of the pending fragments
   (`release-notes/next/*.txt`; with `--promote`, those present at the beta), find the page that should say it: wrong,
   missing or stale there → fix it (shipped behaviour only, user words); a feature no page covers → add it to the
   closest page (and its `covers:`) or a new page. Commit `docs: refresh the docs for <app> <version> (#<issues>)`, then
   `scripts/docs/check.sh` and `scripts/website.sh build` must pass. Nothing to change → say "docs current".
4. CI runs after the notes review, on the release commit itself (tens of minutes): say so in the plan. `main` may move
   during the whole release: never ask anyone to hold landings.
5. Post the plan in one short message: app(s), version(s), stage, docs refresh (pages changed), what runs next. Releasing is outward-facing: wait for the person's go unless they already asked to release these versions.
   A docs commit is pushed to `main` (`git push origin HEAD:main`) after the go, before the preflight.

Checkout: clean tree (compiled notes waiting in `release-notes/` excepted), HEAD on `origin/main` or behind it (the
script fast-forwards; any branch: the push targets `main`). Anything else → stop and say so.

## 2. Preflight

Logs go to `build/release/logs/` (git-ignored; `mkdir -p build/release/logs` first). Run in the background (Bash `run_in_background: true`, `timeout: 7200000`):

```bash
scripts/release.sh <app|all> [--version …] --preflight-only > build/release/logs/preflight.log 2>&1
```

Then a Monitor on `tail -n +1 -F build/release/logs/preflight.log | grep --line-buffered -E '^(::phase|==>|error:|warning:|CI run)'`
(stop it when the command exits). Relay each line as a one-line update:

- Exit 0 + `::phase preflight done` → step 3. `done tagged` → the version is tagged already: step 4's resume command.
- Non-zero → quote the `error:` line and the `::phase <id> failed` id; follow `docs/releasing.md` for that gate. Never
  retry blindly.

## 3. Notes review

1. `scripts/release.sh <app|all> [--version …] > build/release/logs/notes.log 2>&1` (background, `timeout: 7200000`, as above: the
   preflight repeats). Exit 3 + `::phase notes waiting <file>` per app = notes compiled, uncommitted.
2. Open each waiting file in a tab (`workspace_open`, kind file) and show the public text from the log.
3. Wait for the person's explicit OK. Edits to the file are fine; nothing else may change in the tree.
   To abandon: `git checkout -- release-notes && git clean -fd release-notes`.

## 4. Land, CI, build, publish

```bash
scripts/release.sh <app|all> [--version …] --notes-approved > build/release/logs/release.log 2>&1
```

Background (`timeout: 7200000`) + Monitor as in step 2 (also match `^(Published|Released|  release|  appcast|  download)`). Report each
phase as it starts or finishes: commit, `land` (the release commit is on `main`), `ci`, archive, export, sign/verify, dSYMs, `notarize.app` / `notarize.dmg`
(heartbeats `progress elapsed=…`: "still notarizing, Ns"), appcast, push, draft, upload, publish, website; iOS:
`testflight.upload`, `testflight.processing` (heartbeats), `testflight.notes`, `testflight.review`, `github`.
`::phase ci waiting <url> eta=<N>m` → "CI: <url>, about N min"; each `CI run …: x/y jobs done` → "CI: x/y jobs done". A
line every ~60 s; if none comes, read the log tail and say what it is doing. CI red: link the run; `--ci-waived "<why>"`
only if the person decides it (never your default).
The archive phase prints xcodebuild output, not markers: during it say "archiving" every minute or two.

- Exit 0 + `::phase release done <url>` (one per app with `all`) → step 5.
- Failure → the `error:` line, the failed phase, and what the script said about state. Before
  `land` nothing left this Mac. After it the release commit stays on `main`: the same command resumes it; a code fix
  lands first, then HEAD goes to `main` and the same command releases it (`docs/releasing.md` step 4). "Still pending"
  notes = some landed during the review: drop the waiting notes and go back to step 3. Publish never rebuilds.
  Rerunning `/ptr:release` picks up from `--status`.

## 5. Wrap up

- Links: the GitHub Release(s) from `::phase release done`, the appcast `https://percolator.updates.butitworks.com/appcast.xml`
  (Mac; a beta: `…/beta/appcast.xml`, opted-in installs only), TestFlight
  `https://appstoreconnect.apple.com/apps/6833256273/testflight/ios` and the public link
  `https://testflight.apple.com/join/vuqE7yh1` (a beta: group `Beta`, `https://testflight.apple.com/join/2TrhHa1D`; iOS:
  the build waits for Beta App Review).
- A website warning (`::phase website failed`) → say to run `scripts/website.sh deploy`.
- `session_report`: `done` when released; `blocked`/`failed` with the reason otherwise.
