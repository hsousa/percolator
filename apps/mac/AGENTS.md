# Mac app (`apps/mac`)

Thin shell (ADR 0002): platform-free logic lives in Client/UI with package tests (`HostScope`, notifications, `ErrorMessage` & co: `packages/PercolatorUI/AGENTS.md`; `PendingRoutes`, `AppURLRoute`: Client); here only AppKit, `UNUserNotificationCenter`, `AppModel` wiring.

Dirs: `Sources`, `MenuBar` (target `PercolatorMenuBar`), `Shared` (in both app and helper), `UITests` (`UITests/AGENTS.md`). Daemon counterparts: `packages/PercolatorCore/Sources/PercolatorCore/{Remote,MenuBar,Notifications,Simulators}/AGENTS.md`.

`Percolator.xcodeproj` (ADR 0011): synced folders (new files need no edit), settings in commented `Config/*.xcconfig`. Read `docs/internals/mac-app.md` Project before editing project, xcconfigs or phases.

## Configurations (never share state)
- Debug: "Percolator Dev", `com.butitworks.percolator.debug`, LaunchAgent `...daemon.debug`, URL scheme `percolator-dev`, menu bar helper `Percolator Dev Menu.app` (`...debug.menubar`). Release: "Percolator", `com.butitworks.percolator`, scheme `percolator`, `Percolator Menu.app` (`...menubar`). Homes: root AGENTS.md. Scheme = `PERCOLATOR_URL_SCHEME`.
- `Contents/Helpers`: daemon + helpers built by `Scripts/embed-daemon.sh` (matching SwiftPM mode), menu bar app by `embed-menu-bar.sh`, `Percolator Browser Host.app` (#322) by `embed-browser-host.sh` (Debug: ad hoc, absent with warning if CEF can't be fetched; Release: signed, missing CEF fails).
- Debug runs from DerivedData (never installed); app registers its own LaunchAgent. Release install: copy to /Applications. Protocol mismatch → app replaces old daemon itself only when nothing runs in it (`DaemonReplacePolicy`), else banner `replace-daemon-button`. Hosted unit-test run (`LaunchOptions.isUnitTesting`) never registers/connects.

## Launch / state
- Opened URLs arrive via `AppDelegate.application(_:open:)`, NOT `.onOpenURL` (opens a new window); routed by Client `AppURLRoute` (scheme = `AppURLRoute+Scheme`, Shared). Session link `<scheme>://session?id=<host:local>` only for This Mac's host. Selection and invitation links wait in `AppModel.routes` (`PendingRoutes`, invitation 60 s), never connect by themselves.
- `-UITesting`: hosts in `<home>/hosts.json` + in-memory secrets, no notifications/Sparkle/external opens (`AccountLoginFlow.opensInBrowser`), replace requests -> `<home>/ui-test-replace-requested`.

## Recipes
- New setting (client-local): key constant + default in `PercolatorApp.registeredDefaults`, `@AppStorage`, pane control with id; tests that touch Debug defaults snapshot/restore the `com.butitworks.percolator.debug` domain. Host-wide setting: `HostSettingKey` + `HostSettingEditor` (`store.setHostSetting`; success never clears `errorMessage`; `refuse(_:resetControls:)` for client-side refusals) inside `HostSettingsPaneShell`; panes take `host:` and `.id(host.ref)`; honor `\.hostPaneReadOnly` (also in confirm buttons). Project setting: `store.updateProjectSetting` + `SettingWrite.pick` (User scope); scope UI logic lives in Client (`SettingScope`), views never decide scope.
- New wire-backed UI action: store call, refusal → `scene.errorMessage` (`ErrorMessage.text`) or inline sheet error; success selects only if the originating request is still current (host switch clears it: never select another host's session, #267).
- New sheet/route: state in `SceneModel` (counts in `hasOtherPresentation`; cleared by `clearHostState` and `projectsChanged` when its project/session/agent is gone), presented by `RootView`; `reportsPresentation(id)`; pure form/rules type in Client/UI with package tests (Shared only if Mac-only); Return/Esc handling and double-submit guard (clear state before the async send).
- New tab Surface: `Surface` case (daemon-persisted layout), opener via `WorkspaceActions` + `TasksOpening.ops`/`openSingleton`, `scene.willOpen`, toolbar Add item (`add-<x>`), Session menu item, `TabPresentation` title. Agent/terminal leases survive tab moves only because `HostScope` registries are warm (`HostScope.warmSessions` 8): never set warm capacity 0 without deferring release in `AgentTab`/`TerminalTab`. Leases for other tab types are not warm (a move re-attaches).
- New a11y id: set on the element that owns the text; combined `label` carries state words (UI tests read `label`; selectable Text exposes `value`). Menu quirks (macOS 27): a top-level menu Button keeps its id; Toggles and any item in a submenu read `menuAction:`, `Picker` segments expose no ids, Table `contextMenu(forSelectionType:)` items have none: UI tests take them by title from the parent's `menuItems`. Grouped `Form` duplicates rows in the AX tree (use keyed `.id` / `ChangingValue`).
- New notification kind: daemon decides (Core); PercolatorUI `NotificationContent` form → identifier; check `staleIdentifiers`/`removeDelivered` semantics.
- New host-bound registry/lease: add to `HostScope`, close in `HostScope.stop()`; observers hold store/self weakly (PercolatorUI `HostScopeTests`; app wiring: Mac `HostScopeTests`).

## AppKit/SwiftUI gotchas (macOS 27)
- Never lay an NSView (overlay/background) over SwiftUI content to catch events: AX hit test answers the nearest exposed ancestor, children "not hittable" (#174, #299). Middle-click = local event monitor from a zero-size anchor view.
- Container `HStack` with `reorderContainer`/`dragContainer`/`dropDestination` (and `SessionWorkspaceView`) needs `.accessibilityElement(children: .contain)` BEFORE those modifiers, else first tab's AX frame swallows the row / surfaces unhittable.
- No idle SwiftUI `dropDestination`/`onDrop` over an agent surface (#450): it registers `public.data`+`public.item`, AppKit matches by conformance, so in front of the composer it eats Finder drops (`isEnabled: false` keeps the registration). Workspace tab destination = `.background` leaf only while `scene.draggedTab != nil` (`ComposerDropRoutingTests`); an AppKit view instead breaks SwiftUI's release routing (`TabMoveUITests`).
- Sidebar = one flat `List` (`SidebarRow.rows`); daemon owns order (`store.applySidebar`, never reorder locally). Click selection breaks if a row carries `.reorderable`, `.draggable(containerItemID:)`, Identifiable `.draggable`, row-level `onGeometryChange` or a row drop destination: rows use plain `.draggable(payload)` (`SidebarDragSource`, also on the group header Button), frames via a `.background` reader (count appear/disappear, never delete on disappear), ONE List-level `dropDestination` (pointer y = List `.global` minY + `location.y`), feedback in one List-level overlay. Cancel `.ended` arrives ~2 s late (`TabDragWatchdog` clears dimming). Consecutive group headers share one List row (`.groupRun`; rows pad to 32pt).
- Native selection off via PercolatorUI `NativeSelectionSuppressor` (walks to the `NSTableView`); fill = `SidebarSelectionBackground`; row content must not change with selection. List insets zeroed; projects are `Group`s not `Section`s.
- Popup `NSMenu` must be popped from a main run-loop callout (`CFRunLoopPerformBlock`), not inside a main-actor job (nested run loop drains no other main jobs).
- `NSTextInputClient` conformances are `@preconcurrency`. Browser `onFocus` closures must not capture the view (`scene.browserFocusHandler` holds the scene weakly).
- Pre-sized `NSImage` for menu labels; `Grid` not `LazyVGrid` in popover ScrollView; focus writes in a first `.task` are dropped. Icon picker state = `@State` flow held by the owner button, not the transient popover.
- Settings window: `Settings` scene + `NavigationSplitView` pins 900x492; `SettingsWindowSizing` owns size (660x560 per open, min 560x460); must fit 1024x768 with Dock: no pane with large fixed min height.
- `HostStateView` replaces content for `replacesContent` states except while reconnecting with shown page/pane content.

## Feature invariants
- Menu bar helper (#110): separate process, own `DaemonStore`; confirmations via modal `NSAlert` (default = when idle, #494); quit/restart only via `daemon.shutdown`, never `launchctl`. No UI test: verify by hand.
- Person ticket (#489): `PersonTicketFetcher` (Shared) only after the socket's nonce (#515; a MachService message launches a stopped daemon); app iff `LaunchOptions.fetchesPersonTicket`, helper unless `PERCOLATOR_HOME`.
- Drain (#494): `ConnectionBanner` = mismatch drain (`replace-daemon-now-button`), `restart-when-idle-button`, connected `DaemonDrainBanner` (`daemon-drain-*`).
- Start daemon: `launchctl kickstart` without `-k`, retried 1 s x15; registration problem/mismatch beat generic messages.
- Remove Project: `sessionBusy` re-asks with `afterBusy: true`; `StoreMembership` changes clean other windows' state.
- `ProviderAvailability.composerBlock` (RAW providers: Client AGENTS.md); `AgentTab` always passes `onFork` (surface gates). New Session always sends explicit provider+account.
- Unavailable provider (#457): Switch offered per `ProviderSwitchOffer` (Client); every "Set up X…" goes through `AppModel.openAgentsSettings`. Ids: `docs/internals/mac-app.md`.
- Link clicks: `HostScope.linkOpener` → pure `LinkOpening.decide`; limit-banner link = system browser. Other `file:` links: `LocalFileLink`.
- Browser (#320): no WKWebView. `BrowserBackend.kind(isLocal:)`: This Mac = `BrowserHostTabView`, remote = `BrowserRemoteTabView`; both share `BrowserHostToolbar` (all `browser.*` requests on the daemon tab). Clear wording = "cookies and storage". Read `docs/internals/mac-app.md` Browser tab before changing the toolbar, its menu/ids, dev servers, appearance, clear, favicon or the inspector split.
- Web Inspector (#417, ADR 0003): `BrowserInspectorCommand` = ONE title/enablement rule (`browser-menu-inspector`, Session `menu-web-inspector` ⌥⌘I on the focused tab): any host, `.connected` only. Open/close = store requests; pane follows `BrowserTab.inspector` only (daemon close = collapse, no reopen).
- Browser host view: ⌘-chords (bar ⌘Q, ⌃⌘Space) -> page as down+fake up; unhandled re-fed to main menu only. Remote media: lease on first non-zero size (attach from `onGeometryChange` AND `onAppear`); never sends `browser.geometry`; copy -> THIS Mac's pasteboard.
- Preview tabs (#476): `PreviewTab` leases `host.filePreviews` by (session, stored path) while on screen (unarchive = `restart`: the daemon ends watches silently on archive); opened only by `WorkspaceActions.openPreview` (transcript: `HostScope.transcriptFiles`; no Add/menu entry). Open in Default App only through the `DefaultAppPolicy` allow-list. Read `docs/internals/mac-app.md` Preview tab before changing `PreviewActions` or its ids.
- Simulator tabs: Protocol's `SimulatorTab` is shadowed by the view (qualify). No warm capacity; stream stopped synchronously (`Task.immediate`). Attach takes a FRESH screenshot (resets full-res state); once in the draft it reveals the agent tab (`WorkspaceActions.revealAgent`: un-collapse + select + focus; no-op when already shown, never opens one).
- Image size (#271): this Mac's default, project setting overrides; resolved per new attachment in `ComposerDraftHost.hooks`. Wiring: `docs/internals/mac-app.md`.
- Screenshot full resolution (#312; toast: PercolatorUI, chunks: Client): local file read only through `LocalFullScreenshotReader`. Read `docs/internals/mac-app.md` before changing the read or its fallback.
- Toast Save… (#392): `NSSavePanel` as a sheet on the clicked window (`NSApp.currentEvent?.window ?? keyWindow`), never free-standing when a window exists (it opened unseen); toast + `now()` taken and held busy at the click, before the task.
- Quarantine (#536): a file written from remote bytes needs `FileQuarantine.for(host.connection).apply`; switch never a host setting. Read `docs/internals/mac-app.md` first.
- Notifications: `NotificationController` (PercolatorUI) = the ONE `notificationEvents` consumer; `viewing` = session in the key window of the active app; `-UITesting` uses the Null center.
- Site approval notification (#321): identifier `<host>|<session>|site` (never change: delivered ones must still match), retracted once no approval is pending. Read `docs/internals/mac-app.md` before changing it.
- Agent reveal (#67; rule: Client AGENTS.md): each window's `SceneSideEffects` iterates its shown host store's `layoutReveals()` (task keyed host+store) → `SceneModel.reveal`. Never raise/activate a window or switch its session. `LayoutRevealUITests` sends `layout.reveal` via `ToolConnectionHelper.send`.
- #632/#633: no body reads `scene.state` (only `ScenePersistence`) or slot `snapshot`: rows `slots.status(for:)`, `scene.isSelected`; views `SceneModel` cells (new field: `project(from:)`; read-once values: `unobservedState`). Budgets: `store.setHostSetting`.
- #634: workspace/panels/strips take `WorkspaceFacts`, no `Session` (only `SurfaceBody`; actions read the store). Agent surface inputs: `AgentSurfaceInputs`; closures only in `AgentSurfaceHost`. Pinned: `WorkspaceBodyRunTests`. ADR 0016: agent state `scene.surfaceState(for:)`; no `.id` on `AgentTab` (`AgentTabTarget`).
- Session naming pane: all edits through `SessionNamingPaneModel.write(for:)` (mirrors daemon limits); built-ins `apple`/`cheapest` toggled, never removed.

## Browser site approval (#321)
- Sheet buttons arm 1 s after each appearance, Return = Deny, Escape ignored; one window presents a request (others rely on the notification). Clear = "cookies and storage", never "all site data".
- Read `docs/internals/mac-app.md` before changing the site or person (#492) approval sheet or its window, the unverified banner, Settings > Browser sites, or the remote inspector.

## Release (#114, #264)
- `scripts/release.sh`; read `docs/releasing.md` (gates, versions `YY.N`, notes) before changing it. Sparkle app-only, off in Debug/UI/unit tests. `scripts/tests/test-release.sh` (~5 min).
