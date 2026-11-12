# iOS app (`apps/ios`)

Design: `docs/adr/0002-ios-client-architecture.md`.

- Universal, iPhone-first, XcodeGen (`project.yml`, scheme/module `PercolatorIOS`; `Info.plist` committed). Imports Protocol, Client, UI only (`LayeringGuardTests`: Swift files + `project.yml`; app module names in `appModuleNames["ios"]`).
- `build.sh --ios [--release]`, `test.sh --ios` (`PercolatorIOSTests`, hosted by Debug: app glue only). Test lane = this worktree's simulator `ptr-<slug>-iPhone` by UDID (`scripts/ios-simulator.sh` -> `xcslot sim ensure`: created and registered to the worktree; `PERCOLATOR_IOS_SIMULATOR=<udid>` overrides).
- Flavors never share state, pair only with same-flavor daemons: Debug `com.butitworks.percolator.ios.debug`, Release `com.butitworks.percolator.ios`; App Group `group.<app id>`; keychain group `$(AppIdentifierPrefix)<app id>`; extensions `<app id>.{share,widgets,intents}` (#427), each with both entitlements + matching App ID. Swift reads them only via `AppFlavor` (`Percolator*` Info keys from build settings). Plist keys: `docs/releasing.md` iOS.
- `AppModel`: `HostStorage.appGroup` -> `HostsStore` (no local daemon) + `HostsLifecycle`. Background via `sceneEnteredBackground()` + `beginBackgroundTask` (a plain `Task` races a quick return). Any throw -> `.unavailable`, nothing starts.
- Shell (#430): `NavigationSplitView`; no hosts -> Pair a Mac (`sessions.empty` = container, keeps `sessions.pair`); else rows `sessions.host` until #434.

## UI tests (`PercolatorIOSUITests`, #431)
- Only `test.sh --ui-ios [-only-testing:…]`; takes no screen: any agent may run it. Per-worktree simulator + harness: worktrees run side by side.
- Runner can't spawn: test.sh runs Mac-side `percolator-ui-harness` (`PercolatorUIHarnessKit`) under a reaped `/tmp/pt-*`, port via `TEST_RUNNER_PERCOLATOR_UI_HARNESS`. `startFixture` = fresh `percolatord` + invitation, stopped at teardown. `FixtureDaemon` mirrors Mac `TestDaemon` env/config: new DEBUG knob goes in both.
- App `-UITesting` (DEBUG): temp-dir registry + in-memory secrets per launch; `-PercolatorPairingLink` pairs at launch.

## Pairing (#433)
- `Pairing/PairMacSheet` only draws PercolatorUI `PairingSheetModel` (rules + tests there); one model per presentation (`ShellView.pairing`), presented by its OWN `.sheet(item:)` (read inside a shared sheet's `if let`, the @State was stale: blank sheet). `.onOpenURL` (any `<scheme>://` URL) opens the sheet and `open(url:)`s it: never pairs by itself. Closing while pairing = `cancel()` (half-added host removed).
- Camera = VisionKit `CodeScanner` (asks camera access first). Debug: `StandInScanner` replaces it when `-PercolatorScanLink <link>` is given or the device can't scan (simulator); same `scanned` path; compiled out of Release.
- Device name: `DeviceNameDefaults` (App Group defaults `PercolatorDeviceName`; `-UITesting` memory only) -> `HostsStore.deviceName`; fallback `UIDevice.model`.
- Ids `pair.{scan.message,scan.viewfinder,scan.unavailable,paste,paste.field,paste.error,paste.continue,back,close,confirm.host,confirm.key,confirm.expires,confirm.route.<n>,confirm.name,confirm.known,confirm.pair,pairing,pairing.cancel,unreachable,retry,failed,scanAgain,done,debug.link,debug.scan}`. UI tests: `PairingUITests`.
