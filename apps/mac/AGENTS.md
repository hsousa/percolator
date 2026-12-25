# Mac app (`apps/mac`)

Thin shell (ADR 0002): platform-free logic in Client/UI with package tests; here only AppKit and `AppModel` wiring. Dirs: `Sources`, `MenuBar` (target `PercolatorMenuBar`), `Shared` (app + helper), `UITests` (`UITests/AGENTS.md`). Daemon side: `packages/PercolatorCore/Sources/PercolatorCore/{Remote,MenuBar,Notifications,Simulators}/AGENTS.md`.

`Percolator.xcodeproj` (ADR 0011): synced folders (new files: no edit), settings in `Config/*.xcconfig`. Read `docs/internals/mac-app.md` Project before editing project, xcconfigs or phases.

Read `docs/internals/mac-app.md` (Configurations, Launch, Gotchas, Sidebar, Palette, Features sections, plus the per-feature ones: Browser tab, Preview tab, Open in Default App, Quarantine, Palette forms, Add Project, Unavailable provider, Image size setting, Simulator full-resolution screenshot) before changing: bundle ids/URL scheme/embed scripts/daemon replace, launch + `-UITesting`, tab bars/region cards, drag-drop, sidebar, settings window sizing, palette, New Session, commands, menu bar helper, drain notice, daemon start/repair, browser, preview, simulator tabs, screenshots, quarantine.

## Invariants
- Debug and Release share no state (ids, scheme `PERCOLATOR_URL_SCHEME`, LaunchAgent, menu bar helper, homes).
- Protocol mismatch: the app replaces the old daemon itself only when nothing runs in it (`DaemonReplacePolicy`), else a notice with `replace-daemon-button`.
- Session link `<scheme>://session?id=<host:local>` only for This Mac's host.
- URLs arrive via `AppDelegate.application(_:open:)`, NOT `.onOpenURL` (opens a new window); routed by Client `AppURLRoute`. Selection and invitation links wait in `AppModel.routes` (`PendingRoutes`), never connect by themselves.
- Hosted unit tests (`LaunchOptions.isUnitTesting`) never register/connect/open windows. A test window or key send needs `Tests/Support/TestWindow`; app beeps via PercolatorUI `SystemBeep`.
- No NSView overlay/background over SwiftUI content to catch events (AX hit test breaks); middle-click = local event monitor on a zero-size anchor view.
- No idle SwiftUI `dropDestination`/`onDrop` over an agent surface: it eats Finder drops (`isEnabled: false` keeps registration). Workspace tab destination only while `scene.draggedTab != nil` (`ComposerDropRoutingTests`).
- Container `HStack` with `reorderContainer`/`dragContainer`/`dropDestination` (and `SessionWorkspaceView`): `.accessibilityElement(children: .contain)` BEFORE those modifiers. Each `.reorderable()` item is wrapped in a `ZStack` (#860: on 27.0 a conditional in an item's subtree traps the drag lift).
- `ShellSplit` = sidebar + detail (no `NavigationSplitView` in the main window): ONE live `SidebarView`, placements only move it; hidden/width = `SceneModel.sidebarCollapsed|sidebarWidth` (`ClientSceneState`; bounds `SidebarWidth`), switched only by `toggleSidebar()`. Sidebar toolbar buttons = one `ShellSidebarToolbarItem`; the detail's title item is `.automatic`, never `.navigation` (lands before them).
- Sidebar = one flat `List` (`SidebarRow.rows`); daemon owns order (`store.applySidebar`, never reorder locally). Rows carry no `.reorderable`/`.draggable(containerItemID:)`/row-level `onGeometryChange`/row drop destination (breaks click selection): plain `.draggable(payload)`, ONE List-level `dropDestination`. Row content must not change with selection (`NativeSelectionSuppressor`, `SidebarSelectionBackground`). Never a spacer row. `SpaceStrip`: ONE drop destination; space follows selection via `SpaceFollower`.
- Regions, every non-session detail and the sidebar footer = `regionCard()` cards on `WindowChrome`, the ONE glass behind the whole window (ADR 0057: never a second behind sidebar, toolbar or gutters, it brings a seam); gaps only via `regionGutters()`, which hold the resize handles; chrome NSViews only behind `ShellSplit`, never under workspace content (they take drags); tab bars = a solid row above the surface + `tabBarChrome()`, always shown, never in a `.safeAreaBar` (#1485: its scroll view loses clicks; `SafeAreaBarScrollGuardTests`). Focused region (titles, `⌃⌘`+arrow, #1502) = `SceneModel.focusedRegion`, kept equal to where the keys go by `RegionFocusView` for every tab kind: never a second focus state; a surface focused through SwiftUI honors `\.surfaceFocusRequest`. Nothing scrolls under a bar: no frost, no top-inset scrolling (#1501).
- Pop `NSMenu`s from a main run-loop callout (`CFRunLoopPerformBlock`), never inside a main-actor job.
- `NSTextInputClient` conformances `@preconcurrency`. Browser `onFocus` closures never capture the view.
- Popover ScrollView: `Grid`, not `LazyVGrid`; focus writes in a first `.task` are dropped.
- Settings window: `SettingsWindowSizing` owns size; must fit 1024x768 with Dock: no pane with large fixed min height.
- `HostStateView` replaces content on `replacesContent` states only, not while reconnecting over shown content.

## Recipes
- New client-local setting: constant + default in `PercolatorApp.registeredDefaults`, `@AppStorage`, pane control with id; tests touching Debug defaults snapshot/restore the `com.butitworks.percolator.debug` domain. Host-wide: `HostSettingKey` + `HostSettingEditor` (`store.setHostSetting`; `refuse(_:resetControls:)` for client-side refusals) in `HostSettingsPaneShell`; panes take `host:` + `.id(host.ref)`; honor `\.hostPaneReadOnly` (also confirm buttons); success never clears `errorMessage`. Project setting: `store.updateProjectSetting` + `SettingWrite.pick`; scope logic in Client `SettingScope`, views never decide scope (Exception: simulator services, a shared-only id map: `ProjectSimulatorServicesModel`, ADR 0045.)
- New wire-backed UI action: store call; refusal → `scene.errorMessage` (`ErrorMessage.text`) or inline sheet error; success selects only if the originating request is still current (host switch clears it).
- New sheet/route: state in `SceneModel` (counts in `hasOtherPresentation`; cleared by `clearHostState` and `projectsChanged`), presented by `RootView`; `reportsPresentation(id)`; pure rules type in Client/UI with tests; Return/Esc + double-submit guard (clear state before the async send).
- New tab Surface: `Surface` case, opener via `WorkspaceActions` + `TabOpening.ops`/`openSingleton`, `scene.willOpen`, a `PaletteOpenKind` (the toolbar + opens Open…), Session menu item, `TabPresentation` title. Agent/terminal leases survive tab moves only via warm `HostScope` registries (`HostScope.warmSessions` 8): never warm capacity 0 without deferring release in `AgentTab`/`TerminalTab`.
- A settings row's description = `.settingDetail` (full width under the row), never a second `Text` in the control's label.
- New a11y id: on the element that owns the text; combined `label` carries state words. Menu items in submenus/Toggles/Picker segments/Table context menus have no ids: UI tests take them by title. Never one `.id` on sibling `Section`s. Grouped `Form` duplicates rows in AX (keyed `.id`/`ChangingValue`).
- New notification kind: daemon decides (Core); PercolatorUI `NotificationContent` form → identifier; check `staleIdentifiers`/`removeDelivered`.
- New host-bound registry/lease: add to `HostScope`, close in `HostScope.stop()`; observers hold store/self weakly.
- New command: an `AppCommand` in `AppCommandRegistry.builtIn` (PercolatorUI `Commands/`) + `AppCommandTarget` method (`MacCommandTarget`); never a hand-written menu `Button`; shortcuts read via `activeShortcut`.
- New palette plugin: data + `PaletteEffect`, item ids unique across plugins/hosts, register in `PaletteLauncher.plugins`; built-ins read only `PaletteSource`, act only via `PaletteActions`; a new session action goes in `SessionsPalettePlugin.sessionActions` once. Matcher = `PaletteMatcher`.

## Feature invariants
- Menu bar helper: separate process, own `DaemonStore`; confirmations via modal `NSAlert`; quit/restart only via `daemon.shutdown`, never `launchctl`. No UI test.
- Low-space and high-CPU notifications: posted by the helper, not the app (`HelperNotifications`); wording: PercolatorUI `Notifications/`.
- `PersonTicketFetcher` only after the socket's nonce (a MachService message launches a stopped daemon).
- New window/host/session notice: an item in `WindowNotices` (the one slot above the regions); never an own bar, inset or toolbar item. Rules: PercolatorUI Notices. Connection notice = mismatch drain only; connected drain/older daemon = `daemonRestart`.
- Start daemon: never unregister a running job; `DaemonLauncher` repairs at most once per launch/Start Daemon.
- Remove Project: `sessionBusy` re-asks (`afterBusy`); `StoreMembership` changes clean other windows' state.
- `AgentTab` always passes `onFork`; New Session always sends explicit provider+account. Every "Set up X…" goes through `AppModel.openAgentsSettings`.
- Link clicks: `HostScope.linkOpener` → `LinkOpening.decide`; other `file:` links `LocalFileLink`.
- Browser: no WKWebView; `BrowserBackend.kind(isLocal:)`; both tabs share `BrowserHostToolbar`. Web Inspector: `BrowserInspectorCommand` is the ONE title/enablement rule; pane follows `BrowserTab.inspector` only. Remote media never sends `browser.geometry`; copy → THIS Mac's pasteboard.
- `PreviewTab` opened only by `WorkspaceActions.openPreview`; Open in Default App only via `DefaultAppPolicy`.
- Simulator tabs: Protocol's `SimulatorTab` is shadowed (qualify). No warm capacity; stream stopped synchronously. Attach takes a FRESH screenshot.
- Screenshot full resolution: local file read only through `LocalFullScreenshotReader`. Quarantine: file from remote bytes needs `FileQuarantine.for(host.connection).apply` (never leave one unmarked: a failed mark removes the file); the switch is this Mac's, never a host setting.
- Toast Save…: `NSSavePanel` as a sheet on the clicked window.
- `NotificationController` = the ONE `notificationEvents` consumer.
- Agent reveal: `SceneSideEffects` → `SceneModel.reveal`; never raise/activate a window or switch its session.
- No body reads `scene.state` (only `ScenePersistence`) or slot `snapshot` (but the open simulator popover): use `slots.status(for:)`, `scene.isSelected`, `SceneModel` cells. Workspace/panels/tab bars take `WorkspaceFacts`, no `Session` (only `SurfaceBody`); no `.id` on `AgentTab` (ADR 0016; `WorkspaceBodyRunTests`).
- Palette panel: one per window; dismissed by Esc/⌘K/outside click, NEVER on losing key; keys via `PaletteKeys`, never `onKeyPress`. New Session/New Agent = palette only (`PaletteLauncher.newSessionPage`/`newAgentPage`), never a second palette.
- Project page: project settings live only there; no project home.
- Session naming pane: edits only via `SessionNamingPaneModel.write(for:)`; built-ins `apple`/`cheapest` toggled, never removed.
- An agent's tab closes only through `agent.close` (`WorkspaceActions.close`, ADR 0056); no agent is special and a session may have none.
- Rename/Fork Session, Rename Agent = palette form pages (`scene.request*` → `PaletteLauncher.open*`), never a sheet.
- Person approval sheet/window, unverified notice, remote inspector: read internals before changing.

## Release
- `scripts/release.sh mac`: read `docs/releasing.md`. Sparkle app-only, off in Debug/UI/unit tests. `scripts/tests/test-release.sh` (~20 min).
