# Releasing Percolator

Percolator ships outside the Mac App Store (the sandbox blocks what the daemon does): a Developer ID signed, notarized
app with the hardened runtime, updated in place by [Sparkle 2](https://sparkle-project.org). Archives and the appcast
live in Cloudflare R2 behind `percolator.updates.butitworks.com`. Releases are made from the developer's Mac with
`scripts/release.sh`; there is no CI. Design: `docs/superpowers/specs/2026-10-30-release-distribution-design.md`.

| | |
|---|---|
| Appcast (baked into every build, never changes) | `https://percolator.updates.butitworks.com/appcast.xml` |
| Archives | `https://percolator.updates.butitworks.com/Percolator-<version>.zip` / `.dmg` |
| First-install link (always the latest DMG) | `https://percolator.updates.butitworks.com/Percolator.dmg` |
| R2 bucket | `percolator-releases`, objects at the bucket root |
| Team | `THP5S299RN` |

## One-time setup

1. **Developer ID certificate.** In Xcode > Settings > Accounts > the THP5S299RN team > Manage Certificates, add a
   *Developer ID Application* certificate (only the Account Holder can create it). Check:
   `security find-identity -v -p codesigning` lists `Developer ID Application: … (THP5S299RN)`.
2. **Notarization credentials.** Create an app-specific password at appleid.apple.com, then store it in the Keychain:

   ```bash
   xcrun notarytool store-credentials percolator-notary --apple-id <apple id> --team-id THP5S299RN
   ```

   (`PERCOLATOR_NOTARY_PROFILE` picks another profile name.)
3. **Cloudflare.** Create the R2 bucket `percolator-releases`, connect the custom domain
   `percolator.updates.butitworks.com` to it (R2 > bucket > Settings > Custom Domains), and sign in the CLI:
   `wrangler login`. The hostname belongs to Percolator alone, so `updates.butitworks.com` stays free for other apps.
   Another domain (e.g. `updates.percolator.<tld>`) can be connected to the same bucket later and serves the same paths:
   ship a build whose `PERCOLATOR_FEED_URL` uses it, but never detach this one, since every installed build before that
   keeps checking it.
4. **Sparkle signing key.** Fetch Sparkle into the release packages dir (`scripts/release.sh` refuses to run before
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
   reads) and commit it (it is public). Until it is set, Release builds
   have no updater and `scripts/release.sh` refuses to run.

## Versions and release notes

- **Version** = `YY.N` per platform (`26.1`, `26.2`, …; the first release of a new year restarts at `.1`). The source of truth is
  the annotated git tags `mac/26.1` (later `ios/26.1`): `scripts/release-version.sh mac` prints the next one, and
  `scripts/release.sh` uses it unless `--version` is given. Nothing is bumped after a release; `Config/Project.xcconfig`'s
  `MARKETING_VERSION` is a dev placeholder that the script overrides. The build number stays the commit count.
- **Notes** are fragments, one file per change: `release-notes/next/<issue>.txt`, each line
  `TYPE platforms: Sentence. (#N)` (`NEW` / `FIXED` / `INTERNAL`; platforms `mac`, `ios` or `mac,ios`; none = every
  platform in `release-notes/platforms`). Write one with `/ptr:release-note <issue>` or
  `scripts/release-notes/create.sh <type> [--platform mac,ios] "<note>" <ref>`. Rules: a sub-issue of a feature is
  `INTERNAL` and the feature gets one `NEW` when it ships; a `FIXED` for an unshipped feature is folded into its `NEW`;
  fixes of one kind merge into one line with several refs; one sentence, past tense, under 100 characters.
- **Compile** before releasing: `scripts/release-notes/compile.sh mac 26.1` writes `release-notes/mac/26.1.md`
  (NEW / FIXED / INTERNAL) from every line listing `mac`, removes `mac` from those lines and deletes a fragment
  once no platform is left (a both-platform note survives until iOS has taken it too). Commit the result.
  `scripts/release-notes/read.sh mac 26.1 [private]` prints the public text (no INTERNAL, no `(#N)`).

## Making a release

```bash
scripts/release-version.sh mac                    # the version about to ship, e.g. 26.2
scripts/release-notes/compile.sh mac 26.2         # then commit release-notes/
scripts/release.sh                                # or: scripts/release.sh --version 26.2
```

This builds and checks everything without uploading anything to R2 (it does upload the app and the DMG to Apple's
notary service, as notarization needs): the archive (signed with Developer ID at build
time, helpers included), the export, `codesign --verify --deep --strict` on the app and every helper, the browser
host's framework and helper apps included (every `*.app` in its `Contents/Frameworks`; hardened runtime on, no
`get-task-allow`; each CEF helper keeps exactly the entitlements `scripts/browser-host/sign.sh` gave it, so an export
that dropped one fails here instead of crashing the shipped browser), `get-task-allow` stated false on the app and
the menu bar helper (`apps/mac/Release.entitlements`: the daemon's person check requires it, #542), the Info.plist's feed, key and version,
notarization and stapling of the app and the DMG,
`spctl`, and the new `appcast.xml` (the live one fetched, the new item added and signed with the Keychain key). The
output is in `build/release/<version>/`. The appcast item embeds the public notes (`Percolator-<version>.md`).

- **Notes gate.** It refuses unless `release-notes/mac/<version>.md` exists and no fragment in `release-notes/next/`
  still lists `mac`. An INTERNAL-only release embeds no notes.
- **Versions never repeat or go back.** Before building anything, the script fetches the live appcast and refuses a
  version not greater than every one in it, or a build number not greater than every build in it. The build number is
  the commit count on the current branch (`git rev-list --count HEAD`), so it must grow from release to release:
  release from `main`, after the commits of the previous release.
- **The Keychain key must match.** Right after the archive (which fetches Sparkle), the script reads the public key of
  the Keychain's EdDSA key (`generate_keys -p`) and stops before the export and notarization unless it is
  `Config/Percolator.xcconfig`'s `PERCOLATOR_SU_PUBLIC_KEY`.
- **Clean tree.** The git tree must be completely clean (the compiled notes are committed first), and the tag
  `mac/<version>` must not exist yet.
- **Browser host (CEF).** The archive builds `Contents/Helpers/Percolator Browser Host.app` (#322) from the CEF
  distribution pinned in `scripts/browser-host/cef/VERSION`, fetched by `scripts/browser-host/fetch-cef.sh` into
  `~/Library/Caches/percolator/cef` (135 MB download, once per CEF version): an archive needs the network or a warm
  cache, and fails without it. The host makes the app ~330 MB bigger; notarization covers its nested helper apps and
  framework (each signed inside out with the hardened runtime and a secure timestamp, `scripts/browser-host/sign.sh`).
- **Older items.** `generate_appcast` keeps the newest existing items, up to its `--maximum-versions` default (3 per
  branch), and drops older ones. That is all Sparkle needs: any older install still updates to the newest item.

When the output looks right, publish:

```bash
scripts/release.sh --publish
```

It rebuilds and uploads the zip, the DMG, the DMG again as `Percolator.dmg` (no-cache: it changes with every
release), and finally `appcast.xml` (no-cache), so no client ever sees an appcast naming an archive that isn't uploaded
yet. The versioned zip and DMG keep the default caching: a version is never published twice. After the upload it
creates the annotated tag `mac/<version>` on the shipped commit and asks before pushing it (without a terminal it
prints `git push origin mac/<version>` instead).

## dSYMs (crash symbolication)

Right after the export and its checks, `scripts/release.sh` runs `scripts/dsyms release`: it takes the archive's
`dSYMs/` (the app, the menu bar helper, and those `apps/mac/Scripts/embed-daemon.sh` and `embed-browser-host.sh` put
beside them with `dsymutil`: `percolatord`, `percolator-pty-helper`, `percolator-mcp`, `percolator-sim-worker`,
`xcslot`, the browser host and its helper apps), refuses unless every executable or dylib in the app outside a
`.framework` has a dSYM with its UUID (and unless `dwarfdump` reads the app's own executable), and keeps
`build/dsyms/Percolator-<build>.dSYMs.zip` (with a `uuids.txt` manifest; the work dir is wiped by the next run of the
version, this folder isn't). Frameworks are third-party and not kept: Sparkle, and CEF (its symbols are the
`_release_symbols` download of the version in `scripts/browser-host/cef/VERSION`).

dSYMs are not secret: they are GitHub releases of this repo. Their debug info names the releasing Mac's build paths
(user name, checkout, DerivedData), as the shipped binaries' own strings already do; the source is public. No
`-debug-prefix-map`: a home folder map hides DerivedData's clang module files from `dsymutil` (Xcode runs it with no
extra flags: one warning per module, type info lost), and a checkout-only one still leaves both in compile-dir and
module paths. Never pass a secret as a compiler flag: every `-D` define is recorded in the debug info.

With `--publish` it marks the build's zip pending and uploads every pending zip (never a dry run's): one release per
build, tag `build-<build>` on the built commit (push it first: an unknown commit is refused and the zip stays
pending), never marked latest, asset `Percolator-<build>.dSYMs.zip`. The upload is checked against the SHA-256 digest
GitHub lists for the asset; an asset already there with that digest is not sent again, one with another digest (or
half uploaded) is replaced; 5xx, 429 and network errors are retried (5 attempts, growing waits), anything else (signed
out of `gh`) fails at once. A failed upload only warns: the zip stays pending in `build/dsyms` and the next release, or
`scripts/dsyms upload`, sends it. A verified upload is marked `<zip>.uploaded`. The upload runs before notarization, so
a publish that fails later has still uploaded its dSYMs (harmless: a rebuild of that build replaces them).

To symbolicate a crash report of build N (`CFBundleVersion`):

```bash
scripts/dsyms fetch N              # -> ~/Library/Developer/Percolator/dSYMs/Percolator-N.dSYMs, prints the UUIDs
```

Spotlight indexes dSYMs by UUID there, so Console and `lldb` find them; `atos -o <dSYM>/Contents/Resources/DWARF/<binary>
-l <load address> <addresses>` takes the path. The fetch is checked against the listed digest too.

Shipped binaries are not stripped beyond Xcode's defaults (`STRIP_INSTALLED_PRODUCT` for the app and menu bar helper in
an archive); the SwiftPM helpers and the browser host keep their symbol tables.

## What an update does

Sparkle checks the appcast (it asks the person on second launch whether to check automatically; the app menu has
Check for Updates…), downloads the zip, verifies its EdDSA signature and the Developer ID signature, replaces the app
and relaunches it. The daemon keeps running the old binary until the new app connects: the protocol-version mismatch
flow then replaces it on its own when nothing runs in it, or the banner asks first (live terminals and agents restart).
The Debug app (Percolator Dev) has no feed and never updates.

## Checking a release by hand

- On a clean Mac (or a fresh user account), download `Percolator.dmg`, drag the app to Applications and open it: no
  Gatekeeper warning.
- With an older published version installed, publish a newer one and choose Check for Updates…: Sparkle offers it and
  installs it, and the app relaunches on the new version.

## iOS

The iOS app ships through TestFlight (internal testing only for now) and later the App Store. Internal builds come
from Xcode Cloud (below); `release.sh` has no iOS path yet (#440), `scripts/build.sh --ios --release` builds Release
for the simulator only. Versions follow the same `YY.N` scheme with tags `ios/<version>` and `ios` release-note
fragments. Design: `docs/adr/0002-ios-client-architecture.md`.

### Xcode Cloud

- Workflow `Beta` (App Store Connect, locked for editing): a push to `origin/release` archives scheme
  `PercolatorCompanion` of `apps/ios/PercolatorCompanion.xcodeproj` for internal TestFlight testing. Renaming the
  project or scheme means editing the workflow too. Ship: `git push origin main:release`.
- Watch: `asc --profile percolator xcode-cloud build-runs --workflow-id C82D53E6-1AF1-4348-8668-4904AD31D49E --sort -number`,
  failures: `asc --profile percolator xcode-cloud doctor --run-id <id>`.
- `apps/ios/ci_scripts/ci_post_clone.sh` skips plugin and macro fingerprint validation.
- Xcode Cloud never resolves packages: the iOS project's `Package.resolved` is committed (the only one). After any
  dependency change run `xcodebuild -resolvePackageDependencies -project apps/ios/PercolatorCompanion.xcodeproj
  -scheme PercolatorCompanion` and commit it.
- Build number: Xcode Cloud's own, replacing `CURRENT_PROJECT_VERSION`. Marketing version: `MARKETING_VERSION` in
  `apps/ios/Config/Project.xcconfig`, bumped by hand until #440.

| | Release | Debug |
|---|---|---|
| App ID | `com.butitworks.percolator.ios` | `com.butitworks.percolator.ios.debug` |
| Extensions | `<app id>.notify` (notification service, #1129); reserved: `.share`, `.widgets` (widgets + Live Activities), `.intents` | same, under the Debug id |
| App Group | `group.com.butitworks.percolator.ios` | `group.com.butitworks.percolator.ios.debug` |
| Keychain access group | `$(AppIdentifierPrefix)com.butitworks.percolator.ios` | `$(AppIdentifierPrefix)com.butitworks.percolator.ios.debug` |
| App Store Connect record | "Percolator: Agentic IDE" ("Percolator" is taken), app id `6833256273`, SKU `PERCOLATOR-IOS` | none (development signing only) |
| TestFlight | internal group `Internal` (all builds, feedback on) | none |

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
   Then an internal TestFlight group with the developer's Apple ID: `asc testflight groups …` / `asc testflight testers …`.
4. **API key**: an App Store Connect *Team* key with the App Manager role (Users and Access > Integrations > App Store
   Connect API, or `asc web api-keys create --name Percolator --role APP_MANAGER --output-dir <dir>`): key `Percolator`,
   id `234826U52B`, issuer `d61f93ca-7007-43de-9376-21d2da4aaa01`. The `.p8` lives outside the repo at
   `~/.appstoreconnect/private_keys/AuthKey_234826U52B.p8` (mode 0600; the default lookup path of
   `altool`/`notarytool`); scripts read the ids from `PERCOLATOR_ASC_KEY_ID` / `PERCOLATOR_ASC_ISSUER_ID`. The same
   key serves `notarytool` for CI (#207). Locally it is the `asc` profile `percolator` (`asc --profile percolator …`;
   not the default profile). Apple hands out the `.p8` once: back it up in the password manager; lost = revoke and
   create a new key.

### Decisions

- **Export compliance:** `ITSAppUsesNonExemptEncryption = NO` in the Info.plist. The Noise transport uses only Apple's
  CryptoKit (ChaCha20-Poly1305, X25519, SHA-256), i.e. the encryption within Apple's operating system; no proprietary
  or bundled crypto. Revisit if a non-Apple crypto library is ever added.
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
