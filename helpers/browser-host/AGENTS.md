# Browser host

CEF host `Percolator Browser Host.app` (embedded `Contents/Helpers`), owned by the daemon (`PercolatorCore/Browser/AGENTS.md`). Outside SwiftPM: never list this dir in a Package `exclude:`.

## Layout
- New logic goes in pure C++20 units (std + POSIX, tested without CEF), not `.mm` anonymous namespaces. Every `.mm/.cc/.m` in `src/` except `helper.cc` (linked alone into the 4 helpers) links into the host.
- Switch change = change rows in `units_tests.cc` `TestLaunchSwitches`. Swift twins, keep in sync: `BrowserHostProtocol.swift` (+ `BrowserHostSurface` = `inspector_secret.h` ids, `inspectorSurfaceIdsMatchTheHost` = `TestSecrets`), `BrowserHostInput`, `BrowserRemoteInput` (`allowedCommands`; `hostArgs()` rows in `BrowserRemoteInputHostTests` = arg maps here), `UnixSocketHostLauncher.sandboxOffSwitches`, `PrivateHost` (= `PrivateHostKey`, ADR 0024), `HostAuth.peerRefusedCode` + `UnixSocketHostLauncherTests.peerRefusedLine` (= `socket_server.h` `kPeerRefusedLine`). `BrowserHostProtocolTests.hostFormattedLinesDecode` lines are byte-identical to `protocol_tests.cc` `TestFormat` (`TestNativeEvents` `menu` = `hostFormattedNativeEventDecodes`).

## Build / sign
- `fetch-cef.sh` pins `scripts/browser-host/cef/VERSION`; renames only onto an absent dest (BSD `mv` nests).
- `scripts/browser-host/build.sh [--release]` -> `helpers/browser-host/out/Percolator Browser Host.app` (git-ignored). `-Werror`, `.mm` `-fobjc-arc -fobjc-exceptions`, `-DNDEBUG` always (wrapper is Release). Skipped when `out/.stamp` hash matches (incl. `SIGN_MODE`, identity if non-adhoc). Holds `out/.lock` (`lock.sh`, re-entrant via `BROWSER_HOST_LOCK_OWNER`).
- Bundle: no Alerts helper. `CFBundleVersion` = `<short sha of last commit touching helpers/browser-host>-<CEF version>`; daemon build id = that + `-<executable mtime>` (host computes the same for `ready`/`hello`).
- `sign.sh`: inside out, never `--deep`, always `--options runtime`. Entitlements: renderer allow-jit; gpu allow-unsigned-executable-memory; plugin both + disable-library-validation; empty for plain helper and app. `SIGN_MODE` unset/`adhoc`: identity `-`, disable-library-validation on all (no Team ID); `install`: `$EXPANDED_CODE_SIGN_IDENTITY` required, `--timestamp`; `identity`: same, no timestamp; empty/`-` identity = adhoc (install refuses).
- Changing `entitlements/*.plist` = change `required_entitlements` in `scripts/release.sh` + stub in `scripts/tests/test-release.sh`. Embedding: `apps/mac/Scripts/embed-browser-host.sh` (`apps/mac/AGENTS.md`).
- Team-ID-signed host rejects ad hoc clients (`-67050`): run `drive_host.py` on an adhoc build.

## Tests
- `scripts/browser-host/test.sh` (clang++ ASan+UBSan, `-Werror`, zero warnings; any build failure = exit 1). Policy tests are table rows (url, agent verdict, person verdict): add a row for every new bypass form.
- Real host: `python3 -I tests/drive_host.py <absolute app path> tests/page <pbhtool>` (header = usage; needs Pillow else exit 2; SKIPs without Accessibility trust/active display; `PBH_INSPECTOR=1` = ready + t1 + the inspector block only). Via Swift: real-host suites (`PercolatorCore/Browser/AGENTS.md`). Run both after any host change; `RealBrowserHostLaunchTests` test 1 (net log) on a CEF bump.

## Invariants (every change)
- Token never in argv/env/logs; token fd always closed. The token is the only real gate: the `PeerVerifier` signature check is defence in depth (an exec handoff fools `LOCAL_PEERTOKEN`, #483; its refusal is the one pre-auth answer, `kPeerRefusedLine`, #1260), never relax the token because of it. Socket bound BEFORE `CefInitialize`. Never set `CefSettings.no_sandbox`/`--no-sandbox`; `ForbiddenSwitches()` refused (exit 64), never stripped.
- Never block the CEF UI thread (only exception: the held `<select>` nested run loop). `media_mu` never held across a wait. Signal the host pid alone, never its process group first. Never `_exit` inside `CefShutdown` (drops profile writes; #453 kills only the network service child instead).
- Person-path ops (`input`, `remoteinput`, `appearance`, inspector frontend) dispatch in `Handle` BEFORE the `GivesAgentControl` line; any `cdp` op (even refused) flips the tab to Agent rules, so never send person actions as `cdp`.
- Agent `Network.*`/`Storage.*` never enabled or forwarded; no debugging port except `InspectorBridge`; inspector secret/frontend URL never logged or in an event.
- Declined permission prompts are DISMISSED, never DENY (DENY only for the person's explicit Deny). Nothing native opens from the host.
- Never fetch a favicon outside CEF `DownloadImage` (redirects must be classified). Host classifies Chromium's canonical URL (`OnBeforeBrowse`, redirects), not only the `nav` input; new bypass form = new policy table row.
- Background-only: never key/main/frontmost; integral points, even pixel sizes.

## Read `docs/internals/browser-host.md` before changing
Args/auth/media connection/quit order; page origin rules and known gaps; tab windows and synthetic NSEvent/magnify injection; swipe back/forward hooks (`swipe_nav.h`); native UI broker, `<select>` hook, window guard; CDP gate and `DevToolsRouter`; inspector surface, router and end reasons; screencast/encoder limits; remote input, copy/cut; appearance; favicon; `site.clear`; `ClassifyUrl` (UTS 46 tiers, local-network/link-local); launch/sandbox switches.
