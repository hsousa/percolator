# Browser host

CEF host `Percolator Browser Host.app` (embedded `Contents/Helpers`), owned by the daemon (`PercolatorCore/Browser/AGENTS.md`). Outside SwiftPM: never list this dir in a Package `exclude:`.

## Rules
- New logic in pure C++20 units (std + POSIX, tested without CEF), not `.mm` anonymous namespaces. Every `.mm/.cc/.m` in `src/` except `helper.cc` (linked into the 4 helpers) links into the host.
- Switch change = rows in `units_tests.cc` `TestLaunchSwitches`. Policy tests are table rows (url, agent verdict, person verdict): a row for every new bypass form.
- Swift twins, keep in sync: `BrowserHostProtocol.swift` (+ `BrowserHostSurface` = `inspector_secret.h` ids, `inspectorSurfaceIdsMatchTheHost` = `TestSecrets`), `BrowserHostInput`, `BrowserRemoteInput` (`allowedCommands`; `hostArgs()` rows in `BrowserRemoteInputHostTests` = arg maps here), `UnixSocketHostLauncher.sandboxOffSwitches`, `PrivateHost` (= `PrivateHostKey`, ADR 0024), `BrowserPageElement.swift` (= `page_element.h` caps, args, answer keys; rows of `page_element_tests.cc`), `BrowserPageHistory` (= `page_history.h` JSON), `HostAuth.peerRefusedCode` + `UnixSocketHostLauncherTests.peerRefusedLine` (= `socket_server.h` `kPeerRefusedLine`). `BrowserHostProtocolTests.hostFormattedLinesDecode` lines are byte-identical to `protocol_tests.cc` `TestFormat` (`TestNativeEvents` `menu` = `hostFormattedNativeEventDecodes`).
- Changing `entitlements/*.plist` = change `required_entitlements` in `scripts/release.sh` + stub in `scripts/tests/test-release.sh`. Signing: never `--deep`, always `--options runtime`.
- Run `scripts/browser-host/test.sh` and the real-host `drive_host.py` after any host change (usage: its header).

## Invariants
- Token never in argv/env/logs; token fd always closed. The token is the only real gate: `PeerVerifier` is defence in depth (#483, refusal = `kPeerRefusedLine`), never relax the token because of it. Socket bound BEFORE `CefInitialize`. Never set `CefSettings.no_sandbox`/`--no-sandbox`; `ForbiddenSwitches()` refused (exit 64), never stripped.
- Never block the CEF UI thread (only the held `<select>` nested run loop): every local frame passes it (ADR 0072). A page's IOSurface is read synchronously or not at all. `media_mu` never held across a wait. Signal the host pid alone, never its process group first. Never `_exit` inside `CefShutdown` (drops profile writes; #453 kills only the network service child).
- Person-path ops (`input`, `remoteinput`, `appearance`, `element`, `capture`, `sleep.check`, `section`, inspector frontend) dispatch in `Handle` BEFORE the `GivesAgentControl` line; any `cdp` op (even refused) flips the tab to Agent rules: never send person actions as `cdp`.
- Agent `Network.*`/`Storage.*` never enabled or forwarded; no debugging port except `InspectorBridge`; inspector secret/frontend URL never logged or in an event.
- `element` (ADR 0069): isolated world only, adds nothing to the page, never answers a form value (only filled or not; a password field: label only), also inside an ancestor's text or HTML. DOM properties are read through their prototypes.
- `section` (ADR 0073): own isolated world and binding, never reachable by `cdp`; a click counts only when matched to a named person's input (`section_click.h`). Scripts: `helpers/issue-section/`, shared with other browsers' extensions, so nothing of this host in them.
- Declined permission prompts are DISMISSED, never DENY (DENY only for the person's explicit Deny). Nothing native opens from the host.
- Never fetch a favicon outside CEF `DownloadImage` (redirects must be classified). Host classifies Chromium's canonical URL (`OnBeforeBrowse`, redirects), not only the `nav` input.
- `background` (#1667): only an op that works on a hidden page and is no use of it may be listed in `BringsPageBack`.
- Background-only: never key/main/frontmost; integral points, even pixel sizes.

## Read `docs/internals/browser-host.md` before changing
Build/sign/test mechanics; args/auth/media connection/quit order; page origin rules; tab windows and synthetic NSEvent/magnify injection; swipe nav (`swipe_nav.h`); native UI broker, `<select>` hook, window guard; CDP gate and `DevToolsRouter`; inspector; issue section; page surface/screencast/encoder limits; remote input; appearance; page notes (`element`, `capture`); history, `sleep.check` and `background`; favicon; `site.clear`; `ClassifyUrl`; launch/sandbox switches.
