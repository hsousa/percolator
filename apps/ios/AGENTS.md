# iOS app (`apps/ios`)

Design: `docs/adr/0002-ios-client-architecture.md`. UI-test harness: #431.

- Universal, iPhone-first, XcodeGen (`project.yml`, scheme/module `PercolatorIOS`; `Info.plist` committed). Imports Protocol, Client, UI only (`LayeringGuardTests`: Swift files + `project.yml`; app module names in `appModuleNames["ios"]`).
- `build.sh --ios [--release]`, `test.sh --ios` (`PercolatorIOSTests`, hosted by Debug: app glue only). Test lane = this worktree's simulator `ptr-<slug>-iPhone` by UDID (`scripts/ios-simulator.sh`, registered with xcslot; `PERCOLATOR_IOS_SIMULATOR=<udid>` overrides).
- Flavors never share state, pair only with same-flavor daemons: Debug `com.butitworks.percolator.ios.debug`, Release `com.butitworks.percolator.ios`; App Group `group.<app id>`; keychain group `$(AppIdentifierPrefix)<app id>`; extensions `<app id>.{share,widgets,intents}` (#427), each with both entitlements + matching App ID. Swift reads them only via `AppFlavor` (`Percolator*` Info keys from build settings). Plist keys: `docs/releasing.md` iOS.
- `AppModel`: `HostStorage.appGroup` -> `HostsStore` (no local daemon) + `HostsLifecycle`. Background via `sceneEnteredBackground()` + `beginBackgroundTask` (a plain `Task` races a quick return). Any throw -> `.unavailable`, nothing starts.
- Shell (#430): `NavigationSplitView`; no hosts -> Pair a Mac (scan off until #433); else host rows (`HostConnection.summary`) until #434.
