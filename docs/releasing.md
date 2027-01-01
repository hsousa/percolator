# Releasing Percolator

Percolator ships outside the Mac App Store (the sandbox blocks what the daemon does): a Developer ID signed, notarized
app with the hardened runtime, updated in place by [Sparkle 2](https://sparkle-project.org). Releases are cut on the
developer's Mac (or by an agent there) with `scripts/release.sh mac`; CI only tests (#1143). Each release is a GitHub
Release of this repo, tag `mac/<version>`, holding every file it ships. The Mac and iOS apps release independently;
compatibility is the protocol window (ADR 0036), not the app versions.

| | |
|---|---|
| Appcast (baked into every build, never changes) | `https://percolator.updates.butitworks.com/appcast.xml` |
| Beta appcast (baked too, never changes; opted-in installs, #1274) | `https://percolator.updates.butitworks.com/beta/appcast.xml` |
| First-install link (always the latest DMG) | `https://percolator.updates.butitworks.com/Percolator.dmg` |
| Where both lead | `https://github.com/hsousa/percolator/releases/latest/download/<file>` (302 from the Worker `percolator-updates`) |
| Release assets | `Percolator-<v>.zip`, `Percolator-<v>.dmg`, `Percolator.dmg`, `appcast.xml`, `Percolator-<build>.dSYMs.zip`, a `Percolator<build>-<old build>.delta` per delta source |
| Team | `THP5S299RN` |

The hostname is only a redirect (no storage behind it), so hosting can move without stranding an installed copy: every
build keeps checking the feed URL it was built with. Never let `percolator.updates.butitworks.com/appcast.xml` stop
answering.

## One-time setup

1. **Developer ID certificate.** In Xcode > Settings > Accounts > the THP5S299RN team > Manage Certificates, add a
   *Developer ID Application* certificate (only the Account Holder can create it). Check:
   `security find-identity -v -p codesigning` lists `Developer ID Application: … (THP5S299RN)`.
2. **Notarization login.** An app-specific password (account.apple.com > Sign-In and Security) saved as
   `percolator-notary` in the login keychain file; the command asks for it:

   ```bash
   xcrun notarytool store-credentials percolator-notary --apple-id <apple id> --team-id THP5S299RN --keychain ~/Library/Keychains/login.keychain-db
   ```

   Check (reads only): `xcrun notarytool history --keychain-profile percolator-notary --keychain
   ~/Library/Keychains/login.keychain-db`. Always with `--keychain`: a login saved without it can't be read a few minutes
   after the screen locks (#1292), one in that file can, while the user stays logged in and the keychain has no lock
   timeout (`security show-keychain-info ~/Library/Keychains/login.keychain-db` says `no-timeout`).
   `PERCOLATOR_NOTARY_PROFILE` and `PERCOLATOR_NOTARY_KEYCHAIN` pick another login or file.

   When the login doesn't work the preflight stops and prints that command; it never falls back to the App Store Connect
   API key (iOS, One-time setup 4), whose Admin role is far more than notarizing needs. `PERCOLATOR_NOTARY_USE_ASC_KEY=1`
   uses that key for one release (say, the password was revoked).

   Nothing secret is in the repo or the script's output. The Mac preflight also signs a throwaway binary with the
   Developer ID identity, so a locked login Keychain fails in the first minute, not mid-release.
3. **GitHub CLI.** `gh auth login` with a token that can write releases and dispatch workflows on `hsousa/percolator`
   (`gh auth status`).
4. **Redirect Worker** `percolator-updates` (Cloudflare account of `butitworks.com`, deployed with `wrangler deploy`
   from a folder outside the repo holding the two files below), attached to `percolator.updates.butitworks.com` as a
   Workers **Custom Domain**: that gives the two-level hostname its own certificate (the zone's free one covers only
   `*.butitworks.com`; a plain proxied DNS record there fails the TLS handshake). Check:
   `curl -sI https://percolator.updates.butitworks.com/appcast.xml` = 302 to `…/releases/latest/download/appcast.xml`,
   `…/beta/appcast.xml` = 302 to `…/releases/download/<newest mac tag>/appcast.xml` (with `X-Percolator-Beta-Fallback`:
   GitHub didn't answer, the stable feed instead; anonymous API calls share Cloudflare's egress limit: then
   `wrangler secret put GITHUB_TOKEN`, a fine-grained token with no permissions beyond public read). Local
   `wrangler dev` may need `--compatibility-date` at its workerd's newest date.

   ```js
   // worker.js
   // /appcast.xml, /Percolator.dmg -> the latest GitHub Release's asset (stable only: a prerelease is never latest).
   // /beta/appcast.xml (#1274, ADR 0041) -> the appcast.xml of the newest published mac/* release, prereleases included
   // (GitHub's API, cached 5 minutes; the GITHUB_TOKEN secret, when set, lifts the shared anonymous rate limit); when
   // GitHub can't answer, the stable feed (an opted-in install keeps updating), marked X-Percolator-Beta-Fallback.
   const repo = "hsousa/percolator";
   const files = new Set(["/appcast.xml", "/Percolator.dmg"]);
   const latest = (path) => `https://github.com/${repo}/releases/latest/download${path}`;

   // [YY, N, P, beta K or Infinity]: a release outranks its betas.
   function rank(tag) {
     const m = /^mac\/(\d+)\.(\d+)(?:\.(\d+))?(?:-beta\.(\d+))?$/.exec(tag);
     if (!m) return null;
     return [Number(m[1]), Number(m[2]), Number(m[3] ?? 0), m[4] === undefined ? Infinity : Number(m[4])];
   }
   function newer(a, b) {
     for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return a[i] > b[i];
     return false;
   }

   async function newestMacTag(env) {
     const headers = { "User-Agent": "percolator-updates", Accept: "application/vnd.github+json" };
     if (env.GITHUB_TOKEN) headers.Authorization = `Bearer ${env.GITHUB_TOKEN}`;
     const response = await fetch(`https://api.github.com/repos/${repo}/releases?per_page=50`, {
       headers,
       cf: { cacheTtlByStatus: { "200-299": 300, "400-599": 60 }, cacheEverything: true },
     });
     if (!response.ok) throw new Error(`GitHub ${response.status}`);
     let best = null, bestRank = null;
     for (const release of await response.json()) {
       if (release.draft) continue;
       const r = rank(release.tag_name);
       if (!r || !release.assets.some((a) => a.name === "appcast.xml" && a.state === "uploaded")) continue;
       if (!best || newer(r, bestRank)) { best = release.tag_name; bestRank = r; }
     }
     return best;
   }

   export default {
     async fetch(request, env) {
       const { pathname } = new URL(request.url);
       if (files.has(pathname)) return Response.redirect(latest(pathname), 302);
       if (pathname === "/beta/appcast.xml") {
         let tag = null, reason = "no mac release";
         try { tag = await newestMacTag(env); } catch (error) { reason = String(error.message ?? error); }
         if (!tag) {
           return new Response(null, {
             status: 302, headers: { Location: latest("/appcast.xml"), "X-Percolator-Beta-Fallback": reason },
           });
         }
         return Response.redirect(`https://github.com/${repo}/releases/download/${tag}/appcast.xml`, 302);
       }
       return new Response("Not found\n", { status: 404 });
     },
   };
   ```

   ```jsonc
   // wrangler.jsonc
   { "name": "percolator-updates", "main": "worker.js", "compatibility_date": "2026-11-01", "workers_dev": false,
     "routes": [{ "pattern": "percolator.updates.butitworks.com", "custom_domain": true }] }
   ```

   302, not 301: a cached permanent redirect would outlive a hosting move. Never delete the Worker or detach its domain
   while any installed build may still check the feed.
5. **Sparkle signing key.** Fetch Sparkle into the release packages dir (`scripts/release.sh` refuses to run before
   the key exists, so do it by hand), then generate the EdDSA key pair with Sparkle's tool:

   ```bash
   xcodebuild -resolvePackageDependencies -project apps/mac/Percolator.xcodeproj -scheme Percolator \
     -clonedSourcePackagesDirPath build/release/SourcePackages
   build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   The resolve can stall in Xcode's download of Sparkle's binary artifact; interrupt it and run it again (it picks up
   where it stopped) until `build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/` exists.

   The private key stays in the login Keychain and is **never committed**. Back it up somewhere safe:
   `generate_keys -x sparkle-private-key.txt` (store the file in your password manager, then delete it). Losing it means
   no installed copy can verify a new update until a key rotation is shipped by hand. Put the printed public key in
   `apps/mac/Config/Percolator.xcconfig` as `PERCOLATOR_SU_PUBLIC_KEY = <key>` (the unconditional line `scripts/release.sh`
   reads) and commit it (it is public). Until it is set, Release builds have no updater and `scripts/release.sh`
   refuses to run.

## Versions and release notes

- **Version** = `YY.N` per app (`26.1`, `26.2`, …; the first release of a new year restarts at `.1`), `YY.N.P` for a
  patch (`26.2.1`, P >= 1). Tags `mac/<version>` and `ios/<version>` are the source of truth:
  `scripts/release-version.sh mac|ios` prints the next `YY.N`, used unless `--version` is given. The release commit
  writes the version into `apps/<app>/Config/Project.xcconfig`'s `MARKETING_VERSION` (exactly one unconditional line),
  so the tagged commit builds the version it claims; between releases it keeps the last one.
- **Betas** (#1274, ADR 0041): `YY.N-beta.K`, a prerelease of the next `YY.N` (below, Betas). Beta tags never count
  towards the next `YY.N`; `scripts/release-version.sh <app> --beta` prints the next beta.
- **Build number** (`CFBundleVersion`) = the commit count of the release commit on `main` (`git rev-list --count`),
  shared by Mac and iOS, above every published build.
- **Notes** are fragments, one file per change: `release-notes/next/<issue>.txt`, each line
  `TYPE platforms: Sentence. (#N)` (`NEW` / `FIXED` / `INTERNAL`; platforms `mac`, `ios` or `mac,ios`; none = every
  platform in `release-notes/platforms`). Write one with `/ptr:release-note <issue>` or
  `scripts/release-notes/create.sh <type> [--platform mac,ios] "<note>" <ref>`. Rules: a sub-issue of a feature is
  `INTERNAL` and the feature gets one `NEW` when it ships; a `FIXED` for an unshipped feature is folded into its `NEW`;
  fixes of one kind merge into one line with several refs;
  one short present-tense sentence about what the reader sees (about 60 characters, 80 at most; no mechanics, no
  parentheticals): the style `/ptr:release-note` spells out.
- **Compile**: the release compiles them (`scripts/release-notes/compile.sh mac <v>`): `release-notes/mac/<v>.md`
  (NEW / FIXED / INTERNAL) from every line listing `mac`, which loses `mac`; a fragment goes once no platform is left.
  `scripts/release-notes/read.sh mac <v> [private]` prints the public text (no INTERNAL, no `(#N)`): the website's
  section for `<v>` and TestFlight's text. `scripts/release-notes/history.sh mac <v>` = that text, then
  "Earlier in YY.x": up to 5 earlier releases of the same year with public text, newest first (#1235: Sparkle shows
  only the newest item's notes, so an update from 26.1 to 26.3 still shows 26.2's): the appcast's and the Mac GitHub
  Release's notes.

## Making a release

```bash
scripts/release.sh mac                    # the next version; or --version 26.2 / 26.2.1
scripts/release.sh mac --dry-run          # every gate and the whole build, then the release commit and tag are dropped
```

Order (#1388, ADR 0068): gates, notes review, the release commit pushed to `main`, CI on it, build, tag, publish. `main`
may move at any point; nobody holds landings for a release.

Both apps pending: `scripts/release.sh all` (one notes review, one release commit; below, Both apps at once).

**Agents release with `/ptr:release`** (#1273, `.claude/commands/ptr/release.md`): plan from `--status`, preflight
alone, the notes review in a tab, then the build and publish, each long run in the background with a status line at
least every minute. What it reads from the script:

- `scripts/release.sh mac|ios|all --status`: read-only (it fetches origin's tags), one `::state <app> <version>
  <stage> [detail]` per app. Stage: the app's newest tag unless its GitHub Release is published (`tagged`: no
  verified build in `build/release/` (the `built` stamp plus what resume checks); `built`; `pushed`; `drafted`), else `notes-waiting <file>`, `committed` (HEAD
  holds the version's release commit, landed, its tag missing), `pending N fragments` (the next version), `released <url>`
  or `nothing`. A release list that can't be read, or a malformed fragment, fails: never a guess.
- `--preflight-only`: every gate, then exit 0 (CI runs later, on the release commit) (`::phase preflight done`): nothing compiled,
  committed or built. On a tagged version it resumes nothing (`::phase preflight done tagged`). Not with `--dry-run`.
- `::phase <id> start|waiting|progress|done|skipped|failed [detail]` lines on stdout (fd 3: a command whose output
  the script captures never swallows them). Every `==>` step starts a phase (`resume`, `preflight`, `deltas`,
  `notes`, `commit`, `land`, `ci`, `archive`, `export`, `sign`, `verify`, `dsyms`, `notarize.app`, `dmg`, `notarize.dmg`, `gatekeeper`, `appcast`,
  `push`, `draft`, `upload`, `publish`, `website`; iOS `testflight.upload`, `testflight.processing`,
  `testflight.notes`, `testflight.review`, `github`). A CI wait prints `ci waiting <run url> eta=<N>m` (the
  median of the recent successful `CI` runs on main that took 5+ minutes: a run skipping everything also succeeds) before waiting, then `CI run <id>: x/y jobs done` and a
  `progress` line per minute's poll (never a silent `gh run watch`). Notarization, the TestFlight upload and
  processing print `progress elapsed=<s>s` every `PERCOLATOR_RELEASE_HEARTBEAT` seconds (60). The end: `release done
  <url>` (`dry-run` for a dry run), `notes waiting <file>` before exit 3, `<phase> failed exit=<n>` on any other exit.

1. **Preflight** (nothing is built or changed before all pass): `mac` named (iOS: below); origin's tags fetched first
   (the next version counts them); a clean tree; HEAD level with `origin/main` (behind it, the script fast-forwards HEAD and starts again); the version greater than every `mac/*` tag and than the live appcast's (fetched
   through the redirect; none = first release), the build greater than the appcast's; one `MARKETING_VERSION` line;
   the Sparkle key line, the Developer ID identity, the notary login; the **protocol window** (ADR 0036): HEAD's
   `ProtocolVersion.minimumPeer` must be a frozen number (not `current`), no higher than the newest `ios/*` tag's
   `current`, and if it rose since the newest `mac/*` tag, an `ios/*` tag speaking at least that version must be 90 or
   more days old (TestFlight builds expire after 90 days); the values are read from each tag's `ProtocolVersion.swift`.
   **Delta sources** (#1145): the newest 3 published (non-draft) `mac/*` GitHub Releases below this version, the newest
   stable one always among them (#1274: betas fill the rest); each one's
   `Percolator-<v>.zip` is downloaded into `build/release/archives/` unless already there with the asset's SHA-256
   `digest` (the cache keeps only the current 3, ~330 MB each). A release without that asset, a failed download or
   another digest gives no delta (a warning; installs of it take the full zip); a release list that can't be read
   stops the release.
2. **Notes review.** The release compiles the notes (unless an earlier run left them compiled), refuses any fragment
   still listing `mac`, and prints the public text. With a terminal it asks: edit `release-notes/mac/<v>.md` if needed,
   then type `ok` (anything else stops, notes kept). Without one (an agent) it stops with **exit 3**, the notes
   compiled and uncommitted: the agent opens the file in a tab for the person, waits for an explicit OK (edits
   allowed), then runs `scripts/release.sh mac --version <v> --notes-approved`. `--notes-approved` is refused unless
   compiled notes are waiting; a waiting state allows only what the compile left (the new notes file, fragments
   rewritten or deleted): no new fragment, no other change. Committed notes (compiled by hand earlier) are frozen
   already: no question, and an uncommitted edit to them is refused. A release needs at least one note: a patch that
   only re-signs gets an `INTERNAL mac` fragment. To abandon:
   `git checkout -- release-notes && git clean -fd release-notes`.
3. **Release commit**, pushed to `main` at once: `chore: release Percolator <v> for Mac` (the xcconfig version and the
   notes). `main` moved = made again on the new `main`, gates included, the OK kept; notes that landed during the review
   are pending then, which stops the run: drop the waiting notes and compile again. Any other rejected push drops the
   commit, notes still waiting.
   **CI green for the release commit**: a completed `CI` run of it whose `test` job passed. A run already going (a killed
   release left it) is waited for, never dispatched again; else the script pushes the branch `release-ci/<app>-<v>`,
   dispatches `CI` there, waits, and deletes the branch once green. A failed run stops the release; re-run the command to
   try CI again. While the repo is private CI skips its tests (#313), so nothing can be released; a dry run has no CI.
   `--ci-waived "<why>"` (the person's call, never an agent's default) releases without a green `test` job: nothing is
   dispatched, the warning names the reason and the tag's message records it (`CI waived: <why>`).
   Then the annotated tag `mac/<v>`, local.
4. **Build** the tagged commit: archive (Developer ID at build time, helpers included), export, the menu bar helper then the app re-signed
   with `apps/mac/Release.entitlements` and `App.entitlements` (the app's: also its Safari extension's app group, #1710; Xcode's Developer ID signing drops a stated `get-task-allow` false, #542), `codesign --verify
   --deep --strict` on the app and every helper, the browser host's framework and helper apps included (every `*.app`
   in its `Contents/Frameworks`; hardened runtime on, no `get-task-allow`; each CEF helper keeps exactly the
   entitlements `scripts/browser-host/sign.sh` gave it), `get-task-allow` stated false on the app and the menu bar
   helper (#542), the Info.plist's feed, key, version and build, the Keychain's EdDSA key equal to the xcconfig's (read
   right after the archive, before notarization), the dSYMs (below), notarization and stapling of the app and the DMG (stapling is
   tried for up to five minutes: Apple's ticket can come a little after `Accepted`),
   `spctl`, and `appcast.xml` (this release's item only, `--maximum-versions 1`, its enclosure at
   `https://github.com/hsousa/percolator/releases/download/mac/<v>/Percolator-<v>.zip`, `history.sh`'s notes embedded;
   the delta sources' zips sit beside this one, so `generate_appcast --maximum-deltas 3` makes a delta from each, its
   enclosure at the same release prefix; the old zips stay in `updates/`, never uploaded). The EdDSA key reaches
   `generate_appcast` as a file (`--ed-key-file`): `generate_keys -x` (trusted by the Keychain item, so no prompt)
   exports it into a `mktemp -d` folder (0700), removed right after and on any exit; `generate_appcast`'s own Keychain
   read would ask for the login password and stall an unattended release.
   Output in `build/release/<v>/`; `assets/` holds the five files plus the deltas, `assets.sha256` their digests, `built` the commit.
   **Any failure drops the tag; the release commit stays on `main`.** Run the same command again to release that commit
   (no notes question). It needs a code fix: land it, bring HEAD to `main`, run the same command: HEAD is released under
   the same version, without a second release commit. The fix's own note line would be pending, which is refused: fold
   it into `release-notes/mac/<v>.md`.
5. **Push** the tag. Rejected: it stays local with its build; re-run.
6. **Draft** GitHub Release `mac/<v>` (title `Percolator <v>`, the public notes), then **upload** every asset it lacks
   as complete: judged from the release's asset list (state `uploaded`, the built SHA-256 as GitHub's `digest`), never
   from an exit status; a half upload or another digest is replaced; 5xx, 429 and network errors retried with growing
   waits (5 attempts), anything else (signed out of `gh`) fails at once. The create itself is never retried blindly (a
   failed create that GitHub made anyway is found and used: one release per tag).
7. **Publish** it as latest; the script checks GitHub's latest release is it.
8. **Website** (#1181): `scripts/website.sh deploy` from the release commit, so `butitworks.com/percolator/` shows the
   new version's notes (release notes page, anchor `#<v>`) and its number in the download caption (both read
   `release-notes/mac/*.md` at build time; the download link stays `Percolator.dmg`). Needs `wrangler` logged in to the
   `butitworks.com` account (`website/AGENTS.md`). A failure only warns: the release is out; rerun
   `scripts/website.sh deploy`. `--no-website` skips it. iOS releases don't deploy (the page shows Mac notes only).

**Publish never rebuilds.** A re-run of a tagged version (`scripts/release.sh mac` with HEAD on the tag, or
`--version <v>`) checks `build/release/<v>/` against `built` and `assets.sha256`, pushes if needed, uploads only what's
missing and publishes; an already published release is left alone. No verified build of the tag = refused (drop an
unpushed tag and release again). `--dry-run` runs every gate (CI only warns, no notes question) and the whole build,
then drops the release commit and tag; its build can't be published.

**First public release** (#313, #1142): the protocol floor is frozen at 171 (#1166; the script refuses
`minimumPeer = current`), with its `ProtocolFloorGoldens` set. From then on every wire change stays inside the window
(`docs/internals/protocol.md` Window).

The archive builds `Contents/Helpers/Percolator Browser Host.app` (#322) from the CEF distribution pinned in
`scripts/browser-host/cef/VERSION`, fetched by `scripts/browser-host/fetch-cef.sh` into
`~/Library/Caches/percolator/cef` (135 MB download, once per CEF version): an archive needs the network or a warm
cache. The host makes the app ~330 MB bigger; notarization covers its nested helper apps and framework.

## dSYMs (crash symbolication)

After the export's checks, `scripts/release.sh` runs `scripts/dsyms collect`: it takes the archive's `dSYMs/` (the app,
the menu bar helper, and those `apps/mac/Scripts/embed-daemon.sh` and `embed-browser-host.sh` put beside them with
`dsymutil`: `percolatord`, `percolator-pty-helper`, `percolator-mcp`, `percolator-sim-worker`, `percolator-panels`, `percolator-issue-link`, `xcslot`, the browser
host and its helper apps), refuses unless every executable or dylib in the app outside a `.framework` has a dSYM with
its UUID (and unless `dwarfdump` reads the app's own executable), and keeps `build/dsyms/Percolator-<build>.dSYMs.zip`
(with a `uuids.txt` manifest). That zip is an asset of the release (`Percolator-<build>.dSYMs.zip` on `mac/<v>`): no
other tag or release. Frameworks are third-party and not kept: Sparkle, and CEF (its symbols are the
`_release_symbols` download of the version in `scripts/browser-host/cef/VERSION`).

dSYMs are not secret (public by decision): their debug info names the releasing Mac's build paths (user name,
checkout, DerivedData), as the shipped binaries' own strings already do; the source is public. No
`-debug-prefix-map`: a home folder map hides DerivedData's clang module files from `dsymutil` (Xcode runs it with no
extra flags: one warning per module, type info lost), and a checkout-only one still leaves both in compile-dir and
module paths. Never pass a secret as a compiler flag: every `-D` define is recorded in the debug info.

To symbolicate a crash report of build N (`CFBundleVersion`):

```bash
scripts/dsyms fetch N              # -> ~/Library/Developer/Percolator/dSYMs/Percolator-N.dSYMs, prints the UUIDs
```

It finds the release holding `Percolator-N.dSYMs.zip`, checks the download against the listed digest and unzips it.
Spotlight indexes dSYMs by UUID there, so Console and `lldb` find them; `atos -o <dSYM>/Contents/Resources/DWARF/<binary>
-l <load address> <addresses>` takes the path.

Shipped binaries are not stripped beyond Xcode's defaults (`STRIP_INSTALLED_PRODUCT` for the app and menu bar helper in
an archive); the SwiftPM helpers and the browser host keep their symbol tables.

## What an update does

Sparkle checks the appcast (it asks the person on second launch whether to check automatically; the app menu has
Check for Updates…), follows the redirect to the latest release's `appcast.xml`, downloads the zip from that release,
verifies its EdDSA signature and the Developer ID signature (an install of one of the last 3 releases downloads
its delta instead and applies it, falling back to the zip if that fails), replaces the app and relaunches it. A daemon inside the
new build's protocol window keeps running and is replaced silently when idle; one below the floor gets the banner
(ADR 0036). The Debug app (Percolator Dev) has no feed and never updates.

## Checking a release by hand

- On a clean Mac (or a fresh user account), download `https://percolator.updates.butitworks.com/Percolator.dmg`, drag
  the app to Applications and open it: no Gatekeeper warning.
- With an older published version installed, publish a newer one and choose Check for Updates…: Sparkle offers it
  through the redirect, installs it, and the app relaunches on the new version.
- Deltas (#1145): with the previous release installed, Check for Updates…: Console (process `Autoupdate`/`Percolator`,
  search `delta`) shows the `.delta` downloaded and applied, not the zip; from a release two back the update still
  succeeds (its delta or the full zip).

## iOS

The iOS app ships through public TestFlight (external group `Public`, public link
`https://testflight.apple.com/join/vuqE7yh1`; the internal group `Internal` gets every build) and later the App Store,
released from this Mac by `scripts/release.sh ios`, independently of the Mac app (the protocol window, ADR 0036).
`scripts/build.sh --ios --release` builds Release for the simulator only. Design: `docs/adr/0002-ios-client-architecture.md`.

```bash
scripts/release.sh ios                    # the next version from the ios/* tags; or --version 26.2 / 26.2.1
scripts/release.sh ios --dry-run          # every gate, the archive and the export, then the commit and tag are dropped
```

The Mac flow's steps, with these differences:

1. **Preflight**: tools `xcodebuild`, `git`, `gh`, `asc`, `jq`; the API key's `.p8` (`PERCOLATOR_ASC_KEY_PATH`, default
   `~/.appstoreconnect/private_keys/AuthKey_T9A27CZKM9.p8`); the version above every `ios/*` tag; one
   `MARKETING_VERSION` line in `apps/ios/Config/Project.xcconfig`; the protocol window against the `mac/*` tags (the
   same rule, the apps swapped); the build number above every build App Store Connect has (Xcode Cloud's 1-5
   included); the external group `Public` (`PERCOLATOR_TESTFLIGHT_GROUP`); Beta App Review contact details and Test
   Information (beta description, feedback email) set in App Store Connect > TestFlight (a dry run only warns). All
   `asc` calls authenticate with that `.p8` (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY_PATH`), never the
   keychain, which can refuse an agent's shell (-25293, #1447); `PERCOLATOR_ASC_PROFILE` picks a stored `asc` profile
   instead. App `6833256273`. No delta sources: the Mac's
   cached zips are neither fetched nor pruned.
2. **Notes**: `ios` fragments compiled into `release-notes/ios/<v>.md` (none = refused), reviewed as for the Mac.
3. **Release commit** `chore: release Percolator <v> for iOS`, pushed to `main`, CI on it, then the tag `ios/<v>`, local.
4. **Build** the tagged commit: archive scheme `PercolatorCompanion` (Release, `generic/platform=iOS`,
   `CURRENT_PROJECT_VERSION` = the shared build number), automatic signing with the API key
   (`-allowProvisioningUpdates -authenticationKey…`), checked version and build in the archive, then
   `-exportArchive` (`method app-store-connect`, `destination export`, `manageAppVersionAndBuildNumber` false) to an
   `.ipa`, so signing fails before anything is tagged. Output `build/release/ios-<v>/`. Any failure drops the tag, as for the
   Mac.
5. **Push** the tag.
6. **TestFlight**, each step checked first so a re-run resumes: upload (`-exportArchive`, `destination upload`, 5
   attempts; App Store Connect refusing this build number as one it has counts as done), wait for processing
   (`asc builds wait`), What to Test = the public notes as plain text (`New` / `Fixed`, cut to 4000
   characters), en-US, add to `Public`, submit for Beta App Review.
7. **GitHub Release** `ios/<v>` with the notes, `--latest=false` (the Mac's feed follows latest), no assets.

A re-run of a tagged version never rebuilds: it uploads the verified archive (`built` = the commit, `archive.sha256` = its
files' digest) and finishes the
remaining steps; with the GitHub Release made it says it's already released.

## Betas (#1274, ADR 0041)

```bash
scripts/release.sh mac|ios|all --beta              # the next beta of the next version (26.4-beta.1, -beta.2, …)
scripts/release.sh mac --version 26.4-beta.2       # a beta version implies --beta
scripts/release.sh mac --version 26.4 --promote    # the final ships the newest beta's build; or --no-promote
```

- **What a beta is**: the release flow with these differences. Tag `<app>/<YY.N>-beta.<K>` on a release commit on `main`
  (`chore: release Percolator 26.4 beta 2 for Mac[ and … for iOS]`) that sets `MARKETING_VERSION` to the plain `YY.N`
  (the app says `26.4 (build N)`, so its build can become the final) and adds the notes snapshot. Same gates (CI,
  `--ci-waived`, signing, notarization, the protocol window), the same notes review (exit 3, `--notes-approved`),
  resume and `--status`.
- **Notes**: `scripts/release-notes/beta.sh <app> <v>` writes `release-notes/<app>/beta/<v>.md` = every pending line
  for the app, plus `## NEW SINCE BETA <k>` (the public lines absent from the newest earlier beta's snapshot). No
  fragment is consumed. `read.sh` reads it (TestFlight shows the heading as "New since beta k"); no "Earlier in"
  history. The website reads only `release-notes/<app>/<v>.md`.
- **Mac**: a GitHub **prerelease**, published with `make_latest=false` (the script checks latest isn't it), so the stable
  feed, `Percolator.dmg` and `/releases/latest` never see it; no `Percolator.dmg` asset, no website deploy. The
  appcast item's `shortVersionString` is rewritten to `26.4 beta 2` (the feed isn't signed: no `SURequireSignedFeed`;
  turning that on means re-signing after the edit). The preflight also checks the build against the beta feed. Delta
  sources = the newest stable release below this version (what every non-beta Mac runs), then the newest others,
  prereleases included, 3 in all (for finals too).
- **Opt-in** (Mac): Settings > General "Get beta updates" (`UpdateChannel`, defaults key `PercolatorBetaUpdates`,
  shown only with an updater and a baked `PercolatorBetaFeedURL`, which the build check requires): Sparkle's
  `feedURLString(for:)` returns the beta feed. Opted-in installs move to a final when it is the newest release; turning
  it off keeps the beta until a higher stable build (Sparkle never downgrades).
- **iOS**: TestFlight group `Beta` (`PERCOLATOR_TESTFLIGHT_BETA_GROUP`), Beta App Review submitted; a GitHub prerelease
  `Percolator 26.3 beta 1 for iOS`. `Public` only ever gets finals.
- **Protocol window**: only stable tags count as the other app having shipped a protocol for the 90-day rule (and as
  its newest release): betas reach only their testers.
- **Final of a version with betas**: refused without `--promote` or `--no-promote` (`/ptr:release` asks).
  `--no-promote` = an ordinary release (fresh build). `--promote` needs the newest beta's GitHub Release published and
  its commit building this version: notes compiled with `compile.sh <app> <v> --at <beta commit>` (only the fragment
  lines present at the beta, matched by type and text; later ones stay pending), a notes commit on `main`
  (`Promoted: <beta tag>'s build` in its body), the tag `<app>/<v>` on the **beta's** commit. CI and the build aren't
  repeated (the window is). Mac: the beta's zip and DMG, from `build/release/<beta>/` when verified there, else
  downloaded from its prerelease and checked against GitHub's digest, renamed to the final's; a stable appcast item from
  the same zip (no delta from the promoted beta: same build); no dSYMs asset (they stay on the beta's release); then
  latest, website. Sparkle's tools come from the pinned package (`-resolvePackageDependencies` in the preflight when
  `build/release/SourcePackages` lacks them: no archive resolves them). `all --promote` needs a beta of each app it
  releases (one notes commit promotes both); otherwise release the apps one at a time. iOS: no upload; the beta's TestFlight build (refused unless App Store Connect has it) gets What to
  Test, group `Public`, and a review submission only if it has none. `build/release/<v>/promoted` (`<notes commit>
  <beta tag>`) tells a resume what to push.
- `all --beta` / `all --promote`: one notes review, one commit for both, as below.

## Both apps at once (#1245)

```bash
scripts/release.sh all                    # each app's next version; or --version mac=26.3 --version ios=26.2
scripts/release.sh all --notes-approved   # after the one notes review
```

**Agents:** asked to "release", check both apps' pending fragments (`release-notes/next/*.txt` lines for `mac`, `ios`,
or none = both) and, when both have some, offer `all` (one notes review) rather than two separate releases.

1. Each app with something to release runs `scripts/release.sh <app>` itself, Mac first: notes pending or waiting, or
   HEAD its unfinished release (tagged, or a combined commit below). Any other app is skipped with a note; neither =
   refused. `--dry-run`, `--ci-waived`, `--no-website` (Mac) pass through; `--version` takes `<app>=<v>`.
2. **One notes review**: each app compiles its notes and stops (as without a terminal); then one stop (exit 3) lists
   both files and `scripts/release.sh all … --notes-approved`; with a terminal one `ok` for both. A single-app run
   tolerates the other app's waiting notes file and commits only its own, plus the fragments both compiles consumed:
   release the other app's waiting notes next, never drop them (their lines are gone from `next/`).
3. **One release commit, two tags**: the Mac run (`--with ios=<v>`) commits both versions, both notes and the consumed
   fragments as `chore: release Percolator <mv> for Mac and <iv> for iOS`, lands it, waits for CI, builds, tags `mac/<mv>`,
   publishes. Then the iOS run finds its own version landed at HEAD: it builds that commit (same build number, CI green
   already), tags `ios/<iv>` there and publishes.
4. **Failures**: the Mac failing after the landing leaves the shared commit on `main`, no tag; iOS never starts. iOS
   failing drops only `ios/<iv>`. Each prints `scripts/release.sh all … --notes-approved`, which resumes: a released app
   says so, a tagged one resumes, a landed one is built. `scripts/release.sh ios` alone does the same for iOS.

TestFlight builds expire after 90 days: `scripts/release.sh mac` warns when the newest `ios/*` tag is 75 or more days
old.

Signing: the export uses a cloud-managed distribution certificate and creates the profiles it needs, so the API key
must be an **Admin** Team key (One-time setup 4). A key's role and access can't be edited after creation: a key
without them fails the export "Cloud signing permission error" / "No profiles for '<id>' were found"; create a new
one, point `PERCOLATOR_ASC_KEY_ID` (the script's default) and the `asc` profile at it, revoke the old one.

Packages: every `Package.resolved` is committed (#1216): `Package.swift` pins only direct dependencies, and both
apps' archives (`-disableAutomaticPackageResolution`, into `build/release/SourcePackages[-ios]`) build
exactly these transitive versions. After any dependency change re-resolve and commit every resolved file
(`docs/internals/ci.md` Dependencies), else the release archive fails.

Xcode Cloud (workflow `Beta`, branch `release`) is disabled and the branch deleted: never re-enable it; its builds
would take build numbers outside the shared count.

| | Release | Debug |
|---|---|---|
| App ID | `com.butitworks.percolator.ios` | `com.butitworks.percolator.ios.debug` |
| Extensions | `<app id>.notify` (notification service, #1129); reserved: `.share`, `.widgets` (widgets + Live Activities), `.intents` | same, under the Debug id |
| App Group | `group.com.butitworks.percolator.ios` | `group.com.butitworks.percolator.ios.debug` |
| Keychain access group | `$(AppIdentifierPrefix)com.butitworks.percolator.ios` | `$(AppIdentifierPrefix)com.butitworks.percolator.ios.debug` |
| App Store Connect record | "Percolator: Agentic IDE" ("Percolator" is taken), app id `6833256273`, SKU `PERCOLATOR-IOS` | none (development signing only) |
| TestFlight | internal group `Internal` (all builds, feedback on); external `Public` (public link, feedback on; each release's build, after Beta App Review); external `Beta` (public link `https://testflight.apple.com/join/2TrhHa1D`, feedback on; each beta's build, after Beta App Review; #1274) | none |

Every target of a flavor (app and extensions) lists that flavor's App Group and keychain access group. Keychain
Sharing needs no portal step (the group is the team prefix + an id of the team); App Groups do.

### One-time setup

All of it is done (#427); this records how, for a rebuild or a new flavor. Portal and App Store Connect work runs
through the `asc` CLI (Homebrew) where the public API allows it; the rest needs an Apple web session
(`asc web auth login --apple-id <apple id>` in a real terminal: interactive password + 2FA, Account Holder or Admin;
no provider flag, the account has one).

1. **App IDs** (public API): the 10 ids above (`.notify` added in #1124), `asc bundle-ids create --identifier <id> --name "Percolator iOS …"`.
   Capabilities: App Groups on all 10, Push Notifications and Time Sensitive Notifications on the two app ids,
   `asc bundle-ids capabilities add --bundle <resource id> --capability APP_GROUPS|PUSH_NOTIFICATIONS`.
2. **App Groups** (web session): `asc web app-groups create --name … --identifier group.com.butitworks.percolator.ios[.debug] --confirm`,
   then `asc web app-groups assign --group <group resource id> --bundle-id <bundle resource id> --confirm` for each of
   the flavor's 5 ids.
3. **App record** (web session): `asc web apps create --name "Percolator: Agentic IDE" --bundle-id com.butitworks.percolator.ios --sku PERCOLATOR-IOS --auto-rename=false`.
   Then an internal TestFlight group with the developer's Apple ID: `asc testflight groups …` / `asc testflight testers …`,
   and the external one (#440): `asc testflight groups create --app 6833256273 --name Public --feedback-enabled
   --public-link-enabled`. Beta App Review contact details and Test Information: by hand in App Store Connect > TestFlight.
4. **API key**: an App Store Connect *Team* key with the Admin role (Users and Access > Integrations > App Store
   Connect API): the export's cloud signing and profile management need it; an App Manager key (the first one,
   `234826U52B`, revoked) fails "Cloud signing permission error" / "No profiles … were found", and a key's access
   can't be edited after creation. Id `T9A27CZKM9`, issuer `d61f93ca-7007-43de-9376-21d2da4aaa01`. The `.p8` lives
   outside the repo at `~/.appstoreconnect/private_keys/AuthKey_T9A27CZKM9.p8` (mode 0600; the default lookup path of
   `altool`/`notarytool`); scripts read the ids from `PERCOLATOR_ASC_KEY_ID` / `PERCOLATOR_ASC_ISSUER_ID`. The Mac
   release notarizes with its own login instead (One-time setup 2). By hand it is also the `asc` profile `percolator` (`asc --profile percolator …`;
   not the default profile; the release script reads the `.p8`). Apple hands out the `.p8` once: back it up in the password manager; lost = revoke and
   create a new key.

### Decisions

- **Export compliance:** `ITSAppUsesNonExemptEncryption = NO` in the Info.plist. The Noise transport uses only Apple's
  CryptoKit (ChaCha20-Poly1305, X25519, SHA-256), i.e. the encryption within Apple's operating system; no proprietary
  or bundled crypto. Revisit if a non-Apple crypto library is ever added.
- **Privacy** (#1180): Privacy Policy URL `https://butitworks.com/percolator/privacy/`, Support URL
  `https://butitworks.com/percolator/support/`, set by `asc --profile percolator localizations update` (`--type app-info
  … --privacy-policy-url`; the version localization `--support-url`: a new App Store version needs it again). App
  Privacy answers (App Store Connect > App Privacy, or `asc web privacy pull|plan|apply|publish`: web session): data collected = **Identifiers › Device ID** only (the APNs
  token + relay registration id the relay stores, ADR 0033), purpose App Functionality, **not linked** to the user, **not
  used for tracking**; everything else "not collected" (transcripts, photos and files go only to the person's own Mac;
  notification text reaches the relay sealed; the relay's rate-limit log of an IP is transient, not retained for
  any use). Privacy manifests (`PrivacyInfo.xcprivacy`, synchronized folders copy them): app `Sources/` (Device ID as
  above; required reasons UserDefaults CA92.1 + 1C8F.1 App Group, FileTimestamp C617.1 for PercolatorUI `RingReader`'s
  `fstat`), `NotificationService/` (nothing collected, UserDefaults 1C8F.1), Mac `apps/mac/Sources/` (nothing
  collected; UserDefaults CA92.1, FileTimestamp C617.1 + 3B52.1, SystemBootTime 35F9.1, DiskSpace 85F4.1 + E174.1 for
  the embedded daemon). No tracking domains anywhere. A new required-reason API, data leaving the device for our
  servers, or a change to the relay's storage → update the manifest, these answers and the privacy page
  (`website/src/pages/privacy.astro`, its date in `website/src/site.ts`) together.
- **Usage strings** (Info.plist):
  - `NSCameraUsageDescription`: "Percolator uses the camera to scan the pairing code shown on your Mac and to attach photos to agent messages."
  - `NSFaceIDUsageDescription`: "Percolator uses Face ID to unlock your paired hosts."
  - `NSPhotoLibraryUsageDescription`: "Percolator attaches the photos you pick to agent messages." (only if the
    picker needs full access; `PHPickerViewController` needs none)
  - `NSLocalNetworkUsageDescription`: "Percolator connects to Percolator on Macs on your local network."
  - No `NSBonjourServices`: pairing is by QR code or link, nothing browses Bonjour.
- **Push** (ADR 0033, #1128): `aps-environment` = `development` (`Config/Debug.entitlements`) / `production`
  (`Config/Release.entitlements`); the Push capability is on both App IDs, automatic signing adds it to the profiles.
  Info.plist `PercolatorPushRelay` = `PERCOLATOR_PUSH_RELAY` (`https://push.butitworks.com`), `PercolatorPushTopic` =
  the bundle id. Debug registers at the relay with `sandbox: true`, Release with `false`.
  `com.apple.developer.usernotifications.time-sensitive` on the app (both flavors, #1129; the API can't add the
  capability: automatic signing does, else tick Time Sensitive Notifications on the App ID in the portal).
  `UIBackgroundModes` `remote-notification` (the silent `/clear`). The `.notify` extension (`PercolatorNotify`,
  `Config/PercolatorNotify.xcconfig`) has App Group + keychain group only; flavor ids shared via `Config/Flavor.xcconfig`.
- **Device name:** no `com.apple.developer.device-information.user-assigned-device-name` entitlement (`UIDevice.name`
  stays generic); the person names the device at pairing (`HostsStore(deviceName:)`).
