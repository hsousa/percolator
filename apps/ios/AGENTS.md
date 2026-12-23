# iOS app (`apps/ios`)

Design: `docs/adr/0002-ios-client-architecture.md`. Read `docs/internals/ios-app.md` (project, flavors, shell, workspace, palette, new session, settings, push, UI-test harness, pairing, id lists) before changing the matching area.

- Universal, iPhone-first. `PercolatorCompanion.xcodeproj`: same rules as Mac project (ADR 0011); open via `apps/Percolator.xcworkspace`. Imports guarded by `LayeringGuardTests`.
- `MARKETING_VERSION` written only by release commits. TestFlight = `scripts/release.sh ios` (`docs/releasing.md` iOS). Lanes: `build.sh --ios`, `test.sh --ios` (app glue only), `test.sh --ui-ios`.
- Flavors never share state and pair only with same-flavor daemons (bundle id, App Group, keychain group, extensions each with both entitlements). Ids in `Config/Flavor.xcconfig` (included by every target's xcconfig); Swift reads them only via `AppFlavor`. A new extension: `<app id>.<name>` with both entitlements + matching App ID, shares `Sources/AppFlavor.swift` and lists the same `Percolator*` keys in its own Info.plist.
- `AppModel`: any throw -> `.unavailable`, nothing starts; made by `PushAppDelegate.didFinishLaunching`, never a scene's `@State`. Background work via `sceneEnteredBackground()` + `beginBackgroundTask`.
- Copy says host, never Mac. `@SceneStorage("sidebarHidden")` written only while active at regular width.
- Sessions list shows ONE host (`HostButtonModel.shownHost` = the one rule); list `.id(host.ref)`; state `ClientSceneState` (always an explicit host: collapse keys never key `local`). Host popover actions run in its `onDisappear` (a sheet presented while it dismisses never shows). Rows = PercolatorUI sidebar views, flat `SidebarRow.rows(of:)` order. Organize: every change one `sidebar.apply`; ONE flat `ForEach` + `.onMove`, never `.draggable`/`.dropDestination` in the List.
- Detail = `SessionWorkspace`, NO `.id` (ADR 0016); view state never `@State` there but `SceneViewMemory`.
- Workspace: no tab bars; rules pure in PercolatorUI `WorkspacePresentation`; every change `WorkspaceActions` -> `layout.apply`, nothing applied locally. Split = LOCAL `ClientSceneState.splits`, never writes daemon collapse/fractions. Full screen local. Before changing them read `docs/internals/ui.md`: Hosts and workspace (iOS title menu, iOS pane bar, iOS split, iOS full screen), Browser remote viewer (iOS capsule), iOS approval sheets, iOS build queue, Notifications.
- Workspace surfaces (agent, preview, diff, tasks, panel, simulator pane) take and release leases in `.whileInWindow` (`WindowAttachment`), never `onAppear`/`onDisappear` (#1194, #1280: a push replacing a popped detail gets a stray disappear; the surface went blank on screen). `AgentTab` `.id` only per `HostScope`. Simulator tab: remote lane, `isLocal: false`. `BrowserTab` shadows Protocol `BrowserTab` (qualify); remote viewer only, never `browser.geometry`; no inspector.
- Palette/New Session: shared `PaletteModel` + PercolatorUI views; here glue only. New Session = palette only via `IOSNewSession.page`, never a second palette. Row menu Fork per cheap `mayFork`, never `canFork` in a body. New host/project setting = a `Section` in `HostSettingsPage`/`ProjectSettingsPage`, never a route.
- Approval sheets: each its OWN `.sheet(item:)` from `ShellView`; Deny = default, not swipeable.
- Push/notifications: glue only (rules `docs/internals/push.md`). `PercolatorNotify` extension depends on Client + Protocol only (~24 MB budget): never PercolatorUI.
- Notice cards are read-only (`daemon-holding-notice`: a remote can't shutdown/cancel; `trust-notice`: no review here).
- Demo: a real host connecting ends it (`endDemoIfPaired`), never at `addHost`; the demo host never asks for push.
- Pairing: `PairHostSheet` only draws `PairingSheetModel`; own `.sheet(item:)`; `.onOpenURL` never pairs by itself; closing while pairing = `cancel()` (half-added host removed). Debug `StandInScanner` compiled out of Release.
- a11y ids: an id on a `Section` replaces its rows' ids (put on header); toolbar buttons drop `accessibilityValue`. Id lists: internals and `docs/internals/ui.md`.

## UI tests (`PercolatorCompanionUITests`)
- Only `test.sh --ui-ios [-only-testing:…]`; takes no screen. Harness requires bearer token + `Host` header (internals). New DEBUG knob for `FixtureDaemon` goes in Mac `TestDaemon` too; `FixtureSimulator` mirrors Mac `FakeSimulator`; `fake-claude` is checked in, never rewritten.
- `-UITesting` (DEBUG): temp registry + in-memory secrets. `debug.sizeClass` flips windows' `traitOverrides.horizontalSizeClass` (read unset override asserts: `contains` first).
