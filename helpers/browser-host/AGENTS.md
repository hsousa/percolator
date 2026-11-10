# Browser host

CEF host `Percolator Browser Host.app` (embedded `Contents/Helpers`), owned by the daemon (`PercolatorCore/Browser/AGENTS.md`). Outside SwiftPM: never list this dir in a Package `exclude:`.

## Layout
- New logic goes in pure C++20 units (std + POSIX, tested without CEF), not `.mm` anonymous namespaces. Every `.mm/.cc/.m` in `src/` except `helper.cc` (linked alone into the 4 helpers) links into the host.
- Switch change = change rows in `units_tests.cc` `TestLaunchSwitches`. Swift twins, keep in sync: `BrowserHostProtocol.swift`, `BrowserHostInput`, `BrowserRemoteInput` (`allowedCommands`; `hostArgs()` rows in `BrowserRemoteInputHostTests` = arg maps here), `UnixSocketHostLauncher.sandboxOffSwitches`. `BrowserHostProtocolTests.hostFormattedLinesDecode` lines are byte-identical to `protocol_tests.cc` `TestFormat` (`TestNativeEvents` `menu` = `hostFormattedNativeEventDecodes`).

## Build / sign
- `fetch-cef.sh` pins `scripts/browser-host/cef/VERSION`; renames only onto an absent dest (BSD `mv` nests).
- `scripts/browser-host/build.sh [--release]` -> `helpers/browser-host/out/Percolator Browser Host.app` (git-ignored). `-Werror`, `.mm` `-fobjc-arc -fobjc-exceptions`, `-DNDEBUG` always (wrapper is Release). Skipped when `out/.stamp` hash matches (incl. `SIGN_MODE`, identity if non-adhoc). Holds `out/.lock` (`lock.sh`, re-entrant via `BROWSER_HOST_LOCK_OWNER`).
- Bundle: no Alerts helper. `CFBundleVersion` = `<short sha of last commit touching helpers/browser-host>-<CEF version>`; daemon build id = that + `-<executable mtime>` (host computes the same for `ready`/`hello`).
- `sign.sh`: inside out, never `--deep`, always `--options runtime`. Entitlements: renderer allow-jit; gpu allow-unsigned-executable-memory; plugin both + disable-library-validation; empty for plain helper and app. `SIGN_MODE` unset/`adhoc`: identity `-`, disable-library-validation on all (no Team ID); `install`: `$EXPANDED_CODE_SIGN_IDENTITY` required, `--timestamp`; `identity`: same, no timestamp; empty/`-` identity = adhoc (install refuses).
- Changing `entitlements/*.plist` = change `required_entitlements` in `scripts/release.sh` + stub in `scripts/tests/test-release.sh`. Embedding: `apps/mac/Scripts/embed-browser-host.sh` (`apps/mac/AGENTS.md`).
- Team-ID-signed host rejects ad hoc clients (`-67050`): run `drive_host.py` on an adhoc build.

## Tests
- `scripts/browser-host/test.sh` (clang++ ASan+UBSan, `-Werror`, zero warnings; any build failure = exit 1). Policy tests are table rows (url, agent verdict, person verdict): add a row for every new bypass form.
- Real host: `python3 -I tests/drive_host.py <absolute app path> tests/page <pbhtool>` (header = usage; needs Pillow else exit 2; SKIPs without Accessibility trust/active display). Via Swift: real-host suites (`PercolatorCore/Browser/AGENTS.md`). Run both after any host change; `RealBrowserHostLaunchTests` test 1 (net log) on a CEF bump.

## Process, socket, auth
- Args `--socket <path> --profile <abs dir> --token-fd <n> [--native-timeout <1…60>]`; others pass to Chromium except sandbox-off switches. Order: args -> forbidden switch -> `ReadToken(fd)` (fd always closed so helpers never inherit) -> `LockInstance` (`flock` on `<socket>.lock`) -> profile -> bind -> `CefInitialize`. Bad args/token exit 64, lock held 75. Token never in argv/env/logs.
- Profile real-pathed (CEF `cache_path` must be `<root>/Default` under the resolved root, else in-memory). Socket bound BEFORE `CefInitialize`.
- Auth: same uid -> `PeerVerifier` (null when the host has no Team ID) -> pending (<= `kMaxPending` 4, 5 s timer) -> first line `ParseAuth` <= 512 B. Failure = silent close + `auth_failures`; 3 while unowned -> host quits. Later `auth`/`media` on the owner = `invalidRequest`.
- Media = second connection, authenticates like the owner, next line `media`; newer replaces the live one; owner gone closes it. Record layout: `media_channel.h` (BE; flags 1 keyframe, 2 refresh, 8 crop, 0x80 ended; payload <= 4 MiB).
- `media_mu` is never held across a wait (`GetStats` -> dispatch_sync queue -> `media_mu` would deadlock). `MediaBacklog`: past 2 MiB per sid frames drop + `Lost` (caller asks keyframe); ended records always admitted; total > 64 MiB drops the media connection. Sids never reused per connection.
- Quit: `CloseAll` -> when `BrowserRegistry::Live()` = 0 (counted from `CreateBrowser` success, not `OnAfterCreated`): cookie `FlushStore` (<= 2 s) -> `CefQuitMessageLoop` -> socket unlinked only if same dev/inode -> `CefShutdown`; `_exit(0)` 5 s after quit began. Signal the host pid alone, never its process group first (a TERMed network service makes the cookie flush wait its full 2 s).

## Page rules
- Agent origin applies at once, Person only from the next main-frame `OnBeforeBrowse`; any `cdp` op (even refused) -> `AgentControl`. Url-less `tab.create` initial about:blank allowed once.
- KNOWN GAP (CEF 156): WebSocket handshakes never reach the resource handler, so agent `ws://` to loopback/LAN is not blocked; `Network.setBlockedURLs` neither.
- Declined permission prompts are DISMISSED, never DENY (CEF stores a per-origin deny; later prompts never reach the host). Embargo: 3 dismissals of a kind per origin -> 4th ask never reaches the host, page sees denied (kept in profile).

## Tabs (`tab.mm`)
- `kMaxTabs` 16 live + closing (daemon caps 8). One `PBHShadowWindow` per tab (borderless, alpha 0, AX-hidden), parked over `NSScreen.screens` when no viewer (still renders and casts). `DoClose` removes the view (borderless ignores `performClose:`).
- `input` is the daemon Person path only, never the agent. NSEvents go straight to `RenderWidgetHostViewCocoa` responders, never NSWindow/NSApp `sendEvent:`. Gotchas (CEF 156): mouse move must be CEF `SendMouseMoveEvent` (replayed `mouseMoved:` never produced mousemove/hover/cursor); scroll `CGEventCreateScrollWheelEvent2` -> `eventWithCGEvent:` wrapped in `PBHWindowedEvent` (NSProxy faking `window`/`locationInWindow`; bare, Chromium drops wheels / anchors wrong once the tab window is off the screen origin); `CGEventSetTimestamp(clock_gettime_nsec_np(CLOCK_UPTIME_RAW))` right after creation (timestamp 0 = no velocity = no fling bounce; not `mach_absolute_time`); key `calls` replayed through a swapped `inputContext`, `cmd` only `IsAllowedEditingCommand`; NSException -> `invalidRequest`.
- Magnify (#345): `MagnifyEvent` = `CGEventCreate(NULL)` + type 29, undocumented fields 110 = 8, 132 = CGGesturePhase (begin 1/change 2/end 4/cancel 8, NOT NSEventPhase bits), double 113 = magnification (AppKit reads float32: guard requires `(double)(float)m` round-trip), wrapped in `PBHWindowedEvent`; guard failure -> `invalidRequest`. Chromium ignores magnify until the product of (1+m) leaves 0.667…1.5.

## Native UI (`native_ui.h`)
- Nothing native opens from the host. Policy refusals (`NativeUiBroker::Begin`): no viewer, cap 64, second file/permission per tab, second holding select anywhere. `answer`: field not fitting = `invalidRequest` (request kept), unknown/expired id = `applied:false`. `dismiss:"true"` -> `Tab::Refuse`; permission DENY only for the person's explicit Deny. tab.destroy/crash/quit end everything (`CloseAll`: broker `Disconnect` + `SelectEndAll` before any browser closes).
- `<select>`: `select_hook.mm` swizzles private `WebMenuRunner runMenuInView:withBounds:initialIndex:` at the first tab; a taken popup is held in a nested run loop (50 ms slices; the one bounded exception to never-block). Declined = return at once = nothing chosen. Missing method/class = hook not installed (`ClassifySelectHook`).
- Window guard (`window_guard.mm`, swizzles `-[NSWindow orderWindow:relativeTo:]`): non-`PBHShadowWindow` windows ordered in (CEF 156: only `RenderWidgetPopupWindow` pickers) are hidden before order-in, then ended: Escape to its web view + `orderOut:` 100 ms later.

## CDP (`cdp.mm`)
- In-process `SendDevToolsMessage` (no debugging port), <= 64 pending, 30 s timeout. Allowlist, script cap, per-tab rate limit, audit: `cdp_policy.h`. Reply is always `ok`, errors inside `result.m`. `Page.*screencast*` reserved; `Network.*` never enabled or forwarded.
- Gotchas (CEF 156): lone-surrogate escape in `m` fails NSJSONSerialization -> `invalidRequest`; `Runtime.evaluate("location='file:…'")` is stopped in the renderer before `OnBeforeBrowse` (no `nav.blocked`). `PBHDevTools.onEvent` captures the screencast weakly (strong leaks per tab).

## Screencast / media
- One cast per tab fanned out <= 60/s to every encoder session: `PBHMediaSession` by sid (VideoToolbox H.264 each, keyframes on request only, LTR) and the `screencast` op's internal session "op" (outside the sid table). Cast box = largest session budget, viewers never resize the page. `Page.startScreencast` sends the current frame even on a still page. `PBHEncoderWarmUp` (the first VT session must not be HEVC) is not awaited by ready.
- `encode` refusals are ended records (`invalidRequest`/`unknownTab`; limits `kMaxMediaSids`, `kMaxMediaSessionsPerTab` 8, `kMaxMediaSessions` 32). Keyframe > 4 MiB dropped + `maxPixels` = `ShrunkMediaBudget`. 3 failed encoder starts -> ended `encoderFailed` (Core maps to `hostUnavailable`); tab.destroy/crash/quit -> `tabClosed`.

## Remote input (op `remoteinput`)
- A remote viewer's input, person origin: dispatched in `Handle` BEFORE the `GivesAgentControl` line (no `CdpGate`/audit). Exact key sets per type in `ParseRemoteInput`; extra/missing = `invalidRequest` + `stats.input_refused` (the `remote input failed` pending-cap/DevTools-error refusal is not counted). The daemon clamps fractions, the host never does. Mods come in the `input`-op wire order (shift 1, control 2, option 4, command 8), converted once in `CdpModifiers` to the CDP bitmask (Alt 1, Ctrl 2, Meta 4, Shift 8).
- Commands: `kRemoteCommands` (= Swift `allowedCommands`); never clipboard, yank, insert* (`insertTab` as a command types a tab where bare Tab moves focus). The Mac viewer sends AppKit selectors as `commands` for Cmd-arrows/Cmd-delete (bare synthetic keys do nothing there), leaves insert* bare.
- copy/cut = `Runtime.evaluate{SelectionScript(cut)}` (password -> ""; selection > 1048576 UTF-16 units: cut returns "" and deletes NOTHING; `.toWellFormed()` so lone surrogates never reach Foundation JSON); host cap `kMaxSelectionBytes` 1 MiB via `TruncateUtf8`. Clipboard never touched host-side.

## Appearance (op `appearance{scheme}`, `AppearanceScheme` in `args.cc`)
- Person's per-tab light/dark override; args exactly `{scheme}`: `light`|`dark`|`` (clear), else `invalidRequest`. Dispatched in `Handle` BEFORE the `GivesAgentControl` line (person path, origin untouched, no `CdpGate`/audit): `Emulation.setEmulatedMedia{features:[{prefers-color-scheme}]}` on the tab's own DevTools channel. No page/devtools yet -> `invalidRequest` "tab has no page yet"; DevTools error -> `invalidRequest`. Never send as `cdp` (flips tab to Agent rules).

## Favicon (event `favicon{url,png}`, pure rules `favicon.h`)
- `OnFaviconURLChange` -> `PickFaviconUrl` (http(s) by `SubresourceVerdict` with the tab origin, or `data:image/`) -> `DownloadImage(is_favicon: no cookies, 32 DIP)`: an `RT_FAVICON` request through `OnBeforeResourceLoad`, so redirects are classified too. Never fetch a favicon any other way (no NSURLSession, no daemon fetch). `GetAsPNG(2x)` -> `FaviconPayload` (<= 64 px/side, <= `kMaxFaviconPngBytes` 16 KiB = Swift `BrowserFavicon.maxBytes`); anything else `png:""`. `faviconGen` (weak in the callback) drops answers for older candidates or a gone tab. Rate rule = title. Real-host: `RealBrowserHostTests` 12.

## Site clear (op `site.clear{site}`, `tab.mm` `SiteClearJob`, pure rules `site_clear.h`)
- Sent only by the daemon for `browserSites.clear`. Agent `cdp` policy UNCHANGED (`Storage.*`/`Network.*` stay refused; `TestSiteClear` rows).
- Args exactly `{site}`: canonical eTLD+1, 1...253 B of `[a-z0-9.-]`, no leading/trailing/doubled dot (`IsValidSite`; else `invalidRequest`). Needs a browser (DevTools; `VisitAllCookies` never calls back with no cookies).
- Job = internal parked `PBHShadowWindow` + `PageClient` (id `site.clear`, Agent origin, about:blank) + `PBHDevTools`; NOT a tab (not in `tabs_`/`closing_`/`stats.tabs`) but in `BrowserRegistry` (quit waits). Own DevTools path, no `CdpGate`: `Storage.clearDataForOrigin{origin,storageTypes:"all"}` for http/https `<site>` and `www.<site>` (default ports only), `Network.getAllCookies` + `Network.deleteCookies` for cookies whose domain is the site or ends `.<site>`. Both parts always attempted; failure -> `invalidRequest` `site.clear failed: cookies, storage` (names the failed parts).
- One in flight (`SingleFlight`, open until the job's `OnBeforeClose`): second -> `invalidRequest` `busy`; 10 s (`kSiteClearTimeoutSeconds`) -> `site.clear timed out`; quit/crash -> `shuttingDown`/`site.clear failed: renderer crashed`. End of job = pure `ClearLifecycle`; keep the backstop (`kSiteClearBackstopSeconds`).

## Policy (`ClassifyUrl`)
- Pure string check mirroring Chromium/WHATWG (encoded forms classify by address reached); inexact on IDNA/IPv4 quirks; DNS names resolving to local addresses (`*.nip.io`, rebinding) not caught. Host MUST also classify Chromium's canonical URL (`OnBeforeBrowse` incl. redirects), not only the `nav` input.
- UTS 46 folding has no NFKC tables, two tiers (never just extend a list): `IsFoldableCompatibility` -> malformed; `MayFoldToAscii` = wildcard for any ASCII incl. dots (`FoldedTailVerdict`).
- `link-local` (169.254/16, fe80::/10) blocks both origins; `local-network` (loopback, RFC1918, 100.64/10 tailnet, `localhost`, `*.local`, ...) Agent only. Table: `policy_tests.cc`.

## Launch rules / network / sandbox
- Rules: background-only (host `LSBackgroundOnly`, helpers `LSUIElement`, Prohibited activation policy, never key/main/frontmost); notification-centre replacement before CEF starts; started by the daemon/shell; flush cookies on quit; integral points + even pixel sizes. Also disabled: `NetworkTimeServiceQuerying`, `Aim*` features; `--component-updater=url-source=http://127.0.0.1:0/` (one component updates despite `--disable-component-update`).
- Sandbox: never set `CefSettings.no_sandbox` or `--no-sandbox` (helpers still initialize, unsandboxed). `ForbiddenSwitches()` refused twice, never stripped: `main.mm` after `ParseArgs` (exit 64, before token/lock/socket) and `HostApp::OnBeforeCommandLineProcessing` (`_exit(64)` after bind: leaves a stale socket the launcher's probe removes). `helper.cc`: `CefScopedSandboxContext::Initialize` BEFORE `LoadInHelper`, failure exit 1. No sandbox entitlement; `release.sh` asserts Renderer lacks allow-unsigned-executable-memory.
- Unmeasured: Team-ID/identity build (library validation on `libcef_sandbox.dylib`): before a release check by hand that helpers start and `RealBrowserHostTests` #9 passes via a same-team client.
