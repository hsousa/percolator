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
   (cd apps/mac && xcodegen generate --spec project.yml)
   xcodebuild -resolvePackageDependencies -project apps/mac/Percolator.xcodeproj -scheme Percolator \
     -clonedSourcePackagesDirPath build/release/SourcePackages
   build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

   The resolve can stall in Xcode's download of Sparkle's binary artifact; interrupt it and run it again (it picks up
   where it stopped) until `build/release/SourcePackages/artifacts/sparkle/Sparkle/bin/` exists.

   The private key stays in the login Keychain and is **never committed**. Back it up somewhere safe:
   `generate_keys -x sparkle-private-key.txt` (store the file in your password manager, then delete it). Losing it means
   no installed copy can verify a new update until a key rotation is shipped by hand. Put the printed public key in
   `apps/mac/project.yml` as `PERCOLATOR_SU_PUBLIC_KEY` and commit it (it is public). Until it is set, Release builds
   have no updater and `scripts/release.sh` refuses to run.

## Making a release

```bash
scripts/release.sh 0.2 --notes notes.md
```

This builds and checks everything without uploading anything to R2 (it does upload the app and the DMG to Apple's
notary service, as notarization needs): the archive (signed with Developer ID at build
time, helpers included), the export, `codesign --verify --deep --strict` on the app and both helpers (hardened runtime
on, no `get-task-allow`), the Info.plist's feed, key and version, notarization and stapling of the app and the DMG,
`spctl`, and the new `appcast.xml` (the live one fetched, the new item added and signed with the Keychain key). The
output is in `build/release/<version>/`. `--notes` takes Markdown, embedded in the appcast item.

- **Versions never repeat.** Before building anything, the script fetches the live appcast and refuses a version
  already in it, or a build number not greater than every build in it. The build number is the commit count on the
  current branch (`git rev-list --count HEAD`), so it must grow from release to release: release from `main`, after
  the commits of the previous release.
- **The Keychain key must match.** Right after the archive (which fetches Sparkle), the script reads the public key of
  the Keychain's EdDSA key (`generate_keys -p`) and stops before the export and notarization unless it is
  `project.yml`'s `PERCOLATOR_SU_PUBLIC_KEY`.
- **Clean tree.** The git tree must be clean; the only exception is the notes file itself, which may sit untracked (or
  edited) in the repo, e.g. `notes.md` at its root.
- **Older items.** `generate_appcast` keeps the newest existing items, up to its `--maximum-versions` default (3 per
  branch), and drops older ones. That is all Sparkle needs: any older install still updates to the newest item.

When the output looks right, publish:

```bash
scripts/release.sh 0.2 --notes notes.md --publish
```

It rebuilds and uploads the zip, the DMG, the DMG again as `Percolator.dmg` (no-cache: it changes with every
release), and finally `appcast.xml` (no-cache), so no client ever sees an appcast naming an archive that isn't uploaded
yet. The versioned zip and DMG keep the default caching: a version is never published twice.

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
