import Foundation
import PercolatorClient

extension AppCommandRegistry {
    /// The app's commands, in menu order (File's new-item group, then the Session menu).
    public static let builtIn: AppCommandRegistry = {
        do { return try AppCommandRegistry(fileCommands + closeCommands + sessionCommands + findCommands + viewCommands) } catch {
            fatalError("built-in commands conflict: \(error)")
        }
    }()

    private static func text(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }

    private static let window: @Sendable (CommandContext) -> Bool = { $0.hasWindow }
    private static let session: @Sendable (CommandContext) -> Bool = { $0.hasSession }
    private static let browser: @Sendable (CommandContext) -> Bool = { $0.browserFocused }

    private static var fileCommands: [AppCommand] {
        [
            AppCommand(
                id: "new-session", title: text("New Session…"), symbol: "plus.bubble", shortcut: CommandShortcut("n"),
                menu: MenuPlacement(.file, group: 0), isEnabled: window) { $0.newSession() },
            AppCommand(
                id: "new-window", title: text("New Window"), symbol: "macwindow.badge.plus",
                shortcut: CommandShortcut("n", [.command, .shift]), menu: MenuPlacement(.file, group: 0)) { $0.newWindow() },
            AppCommand(
                id: "add-host", title: text("Add Host…"), keywords: ["pair", "remote", "mac"], symbol: "server.rack",
                shortcut: CommandShortcut("h", [.command, .shift]), menu: MenuPlacement(.file, group: 1)) { $0.addHost() },
        ]
    }

    /// File ▸ Close (#1535). Always enabled: Settings and the other windows have no context, the target finds the key window.
    private static var closeCommands: [AppCommand] {
        let menu = MenuPlacement(.close, group: 0)
        return [
            AppCommand(
                id: "close-tab", title: { $0.hasSession ? text("Close Tab") : text("Close") }, shortcut: CommandShortcut("w"),
                menu: menu, inPalette: false, run: { $0.closeTab() }),
            AppCommand(
                id: "close-window", title: text("Close Window"), shortcut: CommandShortcut("w", [.command, .shift]),
                menu: menu, inPalette: false) { $0.closeWindow() },
            AppCommand(
                id: "close-all-windows", title: text("Close All Windows"), shortcut: CommandShortcut("w", [.command, .option]),
                menu: menu, inPalette: false) { $0.closeAllWindows() },
        ]
    }

    private static var sessionCommands: [AppCommand] {
        let menu = { (group: Int) in MenuPlacement(.session, group: group) }
        return [
            AppCommand(
                id: "command-palette", title: text("Command Palette…"), shortcut: CommandShortcut("k"), menu: menu(0),
                inPalette: false, accessibilityID: "menu-command-palette", isEnabled: window) { $0.toggleCommandPalette() },
            // Not a palette row: it opens a palette scoped to the focused agent.
            AppCommand(
                id: "search-transcript", title: text("Search Transcript…"), symbol: "text.magnifyingglass",
                shortcut: CommandShortcut("f"), shortcutScope: .agentFocused, menu: menu(0), inPalette: false,
                accessibilityID: "menu-search-transcript", isEnabled: { $0.agentFocused }, run: { $0.searchTranscript() }),
            // Not a palette row: it focuses the focused panel tab's own search field (#1419).
            AppCommand(
                id: "search-panel", title: text("Search Panel"), symbol: "magnifyingglass",
                shortcut: CommandShortcut("f"), shortcutScope: .panelSearchFocused, menu: menu(0), inPalette: false,
                accessibilityID: "menu-search-panel", isEnabled: { $0.panelSearchFocused }, run: { $0.searchPanel() }),
            // Not a palette row: typing `:` there is (#1171). ⌘L is Open Location's in a browser tab.
            AppCommand(
                id: "go-to-line", title: text("Go to Line…"), keywords: ["line", "jump"], symbol: "arrow.right.to.line",
                shortcut: CommandShortcut("l"), shortcutScope: .editorFocused, menu: menu(0), inPalette: false,
                accessibilityID: "menu-go-to-line", isEnabled: { $0.editorFocused }, run: { $0.goToLine() }),
            // Not a palette row: "This Session" lists Rename Session… (the same step).
            AppCommand(
                id: "rename-session", title: text("Rename Session…"), keywords: ["name", "branch"], symbol: "pencil", menu: menu(1),
                inPalette: false, accessibilityID: "menu-rename-session", isEnabled: { $0.canRenameSession },
                run: { $0.renameSession() }),
            // Not a palette row: "This Session" lists Run Setup Again (#1374).
            AppCommand(
                id: "run-setup", title: text("Run Setup Again"), keywords: ["worktree", "install", "setup"], symbol: "wrench.and.screwdriver",
                menu: menu(1), inPalette: false, accessibilityID: "menu-run-setup", isEnabled: { $0.canRunSetup },
                run: { $0.runSetup() }),
            // Not a palette row: the palette's own Open… is (#1428).
            AppCommand(
                id: "open-tab", title: text("Open…"), symbol: "plus", shortcut: CommandShortcut("t"), menu: menu(1),
                inPalette: false, isEnabled: session) { $0.openTab() },
            AppCommand(
                id: "new-terminal", title: text("New Terminal"), keywords: ["shell"], symbol: "terminal", menu: menu(1), isEnabled: session
            ) { $0.newTerminal() },
            AppCommand(
                id: "new-browser-tab", title: text("New Browser Tab"), keywords: ["web"], symbol: "globe",
                menu: menu(1), isEnabled: session
            ) { $0.newBrowserTab() },
            AppCommand(
                id: "new-simulator-tab", title: text("New Simulator Tab"), keywords: ["ios", "iphone"], symbol: "iphone",
                menu: menu(1), accessibilityID: "menu-new-simulator-tab", isEnabled: session) { $0.newSimulatorTab() },
            AppCommand(
                id: "show-diff", title: text("Show Diff"), keywords: ["changes", "git"], symbol: "plusminus",
                shortcut: CommandShortcut("d"), menu: menu(1), isEnabled: session) { $0.openDiff() },
            AppCommand(
                id: "show-files", title: text("Show Files"), keywords: ["tree", "browse"], symbol: "folder",
                shortcut: CommandShortcut("e", [.command, .shift]), menu: menu(1), isEnabled: session) { $0.openFiles() },
            AppCommand(
                id: "show-tasks", title: text("Show Tasks"), keywords: ["background", "subagents"], symbol: "list.bullet.rectangle",
                menu: menu(1), isEnabled: { $0.canOpenTasks }, run: { $0.openTasks() }),
            AppCommand(
                id: "open-location", title: text("Open Location"), keywords: ["url", "address"], symbol: "link",
                shortcut: CommandShortcut("l"), shortcutScope: .browserFocused, menu: menu(2), isEnabled: browser
            ) { $0.openLocation() },
            AppCommand(
                id: "reload-page", title: text("Reload Page"), symbol: "arrow.clockwise", shortcut: CommandShortcut("r"),
                menu: menu(2), isEnabled: browser) { $0.reloadPage() },
            AppCommand(
                id: "reload-page-from-origin", title: text("Reload Page Without Cache"), keywords: ["hard", "force", "refresh"],
                symbol: "arrow.clockwise", shortcut: CommandShortcut("r", [.command, .shift]), menu: menu(2), isEnabled: browser
            ) { $0.reloadPageFromOrigin() },
            AppCommand(
                id: "copy-page-url", title: text("Copy Page URL"), symbol: "doc.on.doc",
                shortcut: CommandShortcut("c", [.command, .shift]), menu: menu(2), isEnabled: browser) { $0.copyPageURL() },
            AppCommand(
                id: "open-page-in-default-browser", title: text("Open Page in Default Browser"), keywords: ["safari", "external"],
                symbol: "safari", shortcut: CommandShortcut("o", [.command, .option]), menu: menu(2),
                isEnabled: { $0.canOpenPageExternally }, run: { $0.openPageInDefaultBrowser() }),
            AppCommand(
                id: "toggle-web-inspector", title: { $0.webInspectorTitle ?? text("Show Web Inspector") },
                keywords: ["devtools", "web inspector"], symbol: "hammer", shortcut: CommandShortcut("i", [.command, .option]),
                menu: menu(2), accessibilityID: "menu-web-inspector", isEnabled: { $0.canToggleWebInspector },
                run: { $0.toggleWebInspector() }),
            pageNotes,
            AppCommand(
                id: "start-issue-session", title: { $0.workItemOffer?.menuTitle ?? text("Start Session on Issue…") },
                keywords: ["issue", "ticket", "show session"], symbol: "plus.bubble", menu: menu(2),
                isEnabled: { $0.workItemOffer != nil }, run: { $0.openWorkItemSession() }),
            AppCommand(
                id: "insert-issue-reference",
                title: { $0.insertableWorkItem.map(WorkItemReference.menuTitle) ?? text("Insert Reference to Issue") },
                keywords: ["issue", "ticket", "link"], symbol: "text.insert", menu: menu(2),
                isEnabled: { $0.insertableWorkItem != nil }, run: { $0.insertWorkItemReference() }),
            AppCommand(
                id: "toggle-bottom-region", title: text("Toggle Bottom Region"), symbol: "rectangle.bottomhalf.inset.filled",
                shortcut: CommandShortcut("j"), menu: menu(3), isEnabled: session) { $0.toggleBottom() },
            AppCommand(
                id: "toggle-side-region", title: text("Toggle Side Region"), keywords: ["inspector", "side panel"],
                symbol: "sidebar.right", shortcut: CommandShortcut("s", [.command, .option]), menu: menu(3), isEnabled: session
            ) { $0.toggleSide() },
            AppCommand(
                id: "focus-region-left", title: text("Focus Region to the Left"), keywords: ["focus", "move"], symbol: "arrow.left.square",
                shortcut: CommandShortcut(arrow: .leftArrow, [.command, .control]), menu: menu(3), isEnabled: session
            ) { $0.focusRegion(.left) },
            AppCommand(
                id: "focus-region-right", title: text("Focus Region to the Right"), keywords: ["focus", "move"], symbol: "arrow.right.square",
                shortcut: CommandShortcut(arrow: .rightArrow, [.command, .control]), menu: menu(3), isEnabled: session
            ) { $0.focusRegion(.right) },
            AppCommand(
                id: "focus-region-up", title: text("Focus Region Above"), keywords: ["focus", "move"], symbol: "arrow.up.square",
                shortcut: CommandShortcut(arrow: .upArrow, [.command, .control]), menu: menu(3), isEnabled: session
            ) { $0.focusRegion(.up) },
            AppCommand(
                id: "focus-region-down", title: text("Focus Region Below"), keywords: ["focus", "move"], symbol: "arrow.down.square",
                shortcut: CommandShortcut(arrow: .downArrow, [.command, .control]), menu: menu(3), isEnabled: session
            ) { $0.focusRegion(.down) },
            AppCommand(
                id: "next-tab", title: text("Next Tab"), symbol: "chevron.right", shortcut: CommandShortcut("]", [.command, .option]),
                menu: menu(4), isEnabled: session) { $0.cycleTab(1) },
            AppCommand(
                id: "previous-tab", title: text("Previous Tab"), symbol: "chevron.left",
                shortcut: CommandShortcut("[", [.command, .option]), menu: menu(4), isEnabled: session) { $0.cycleTab(-1) },
            AppCommand(
                id: "reopen-closed-tab", title: text("Reopen Closed Tab"), keywords: ["undo", "restore"], symbol: "arrow.uturn.backward",
                shortcut: CommandShortcut("t", [.command, .shift]), menu: menu(4),
                isEnabled: { $0.hasSession && $0.canReopenTab }, run: { $0.reopenClosedTab() }),
            AppCommand(
                id: "go-back", title: text("Back"), keywords: ["history", "previous"], symbol: "chevron.backward",
                shortcut: CommandShortcut("["), menu: menu(5), isEnabled: { $0.hasWindow && $0.canGoBack }, run: { $0.goBack() }),
            AppCommand(
                id: "go-forward", title: text("Forward"), keywords: ["history"], symbol: "chevron.forward",
                shortcut: CommandShortcut("]"), menu: menu(5), isEnabled: { $0.hasWindow && $0.canGoForward }, run: { $0.goForward() }),
            AppCommand(
                id: "next-session", title: text("Next Session"), symbol: "arrow.down.circle",
                shortcut: CommandShortcut("]", [.command, .shift]), menu: menu(5), isEnabled: { $0.hasWindow && $0.canCycleSessions },
                run: { $0.cycleSession(1) }),
            AppCommand(
                id: "previous-session", title: text("Previous Session"), symbol: "arrow.up.circle",
                shortcut: CommandShortcut("[", [.command, .shift]), menu: menu(5), isEnabled: { $0.hasWindow && $0.canCycleSessions },
                run: { $0.cycleSession(-1) }),
        ] + (1 ... 9).map(quickSwitch)
    }

    /// Edit ▸ Find: the focused text preview's find bar (#1171), or the focused browser tab's (its replacing and selection
    /// entries are the editor's alone). ⌘F is Search Transcript's in an agent tab.
    private static var findCommands: [AppCommand] {
        let entries: [(String, String.LocalizationValue, CommandShortcut, EditorFindAction)] = [
            ("find", "Find…", CommandShortcut("f"), .show),
            ("find-and-replace", "Find and Replace…", CommandShortcut("f", [.command, .option]), .showReplace),
            ("find-next", "Find Next", CommandShortcut("g"), .next),
            ("find-previous", "Find Previous", CommandShortcut("g", [.command, .shift]), .previous),
            ("use-selection-for-find", "Use Selection for Find", CommandShortcut("e"), .useSelection),
        ]
        return entries.map { id, title, shortcut, action in
            AppCommand(
                id: id, title: text(title), shortcut: shortcut,
                shortcutScope: action.worksInPage ? .editorOrBrowserFocused : .editorFocused, menu: MenuPlacement(.find, group: 0),
                inPalette: false, accessibilityID: "menu-\(id)",
                isEnabled: { $0.editorFocused || (action.worksInPage && $0.canFindInPage) }, run: { $0.find(action) })
        }
    }

    /// View ▸ Show/Hide Sidebar (#1560), then Wrap Lines (#1172): the focused text preview's wrap. No shortcut: ⌥⌘W is Close All.
    private static var viewCommands: [AppCommand] {
        [
            AppCommand(
                id: "toggle-sidebar", title: { $0.sidebarCollapsed ? text("Show Sidebar") : text("Hide Sidebar") },
                keywords: ["projects", "sessions", "toggle"], symbol: "sidebar.leading", shortcut: CommandShortcut("s", [.command, .control]),
                menu: MenuPlacement(.view, group: 0), isEnabled: window, run: { $0.toggleSidebar() }),
            AppCommand(
                id: "wrap-lines", title: text("Wrap Lines"), menu: MenuPlacement(.view, group: 2), inPalette: false,
                accessibilityID: "menu-wrap-lines", isEnabled: { $0.previewWraps != nil }, isChecked: { $0.previewWraps == true },
                run: { $0.toggleWrapLines() }),
        ] + (1 ... 9).map(showSpace)
    }

    static func spaceCommandID(_ number: Int) -> String { "switch-space-\(number)" }

    /// No item at all without a tab that could take notes: an older daemon has none.
    private static var pageNotes: AppCommand {
        var command = AppCommand(
            id: "toggle-page-notes", title: { ($0.pageNotes ?? .open(.page)).title }, keywords: ["annotate", "comment", "element", "control", "feedback"],
            symbol: "text.bubble", menu: MenuPlacement(.session, group: 2), accessibilityID: "menu-page-notes",
            isEnabled: { $0.pageNotes?.isEnabled ?? false }, run: { $0.togglePageNotes() })
        command.hidesWhenUnavailable = true
        return command
    }

    /// ⌃1–9 (#1581): the nth space of the strip; only as many items as there are spaces. Not palette rows: the Spaces section
    /// lists them.
    private static func showSpace(_ number: Int) -> AppCommand {
        let index = number - 1
        var command = AppCommand(
            id: spaceCommandID(number),
            title: { $0.spaceNames.indices.contains(index) ? text("Show “\($0.spaceNames[index])”") : text("Show Space \(number)") },
            shortcut: CommandShortcut(Character("\(number)"), .control), menu: MenuPlacement(.view, group: 1), inPalette: false,
            isEnabled: { $0.spaceNames.indices.contains(index) }, run: { $0.switchToSpace(at: index) })
        command.hidesWhenUnavailable = true
        return command
    }

    /// ⌘1–9: the nth session the sidebar shows, named after it. Not palette rows: the Sessions section lists sessions.
    private static func quickSwitch(_ number: Int) -> AppCommand {
        let index = number - 1
        return AppCommand(
            id: "switch-session-\(number)",
            title: { $0.quickSwitchNames.indices.contains(index) ? $0.quickSwitchNames[index] : text("Session \(number)") },
            shortcut: CommandShortcut(Character("\(number)")), menu: MenuPlacement(.session, group: 6), inPalette: false,
            isEnabled: { $0.quickSwitchNames.indices.contains(index) }, run: { $0.switchToSession(at: index) })
    }
}
