import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// What a test's commands did, in order.
@MainActor final class CommandLog: AppCommandTarget {
    var entries: [String] = []
    /// The pages commands open in the palette, by command id (none: they run).
    var pages: [String: PalettePage] = [:]

    func newSession() { entries.append("newSession") }
    func palettePage(forCommand id: String) -> PalettePage? { pages[id] }
    func newWindow() { entries.append("newWindow") }
    func addHost() { entries.append("addHost") }
    func toggleCommandPalette() { entries.append("toggleCommandPalette") }
    func renameSession() { entries.append("renameSession") }
    func runSetup() { entries.append("runSetup") }
    func searchTranscript() { entries.append("searchTranscript") }
    func searchPanel() { entries.append("searchPanel") }
    func goToLine() { entries.append("goToLine") }
    func find(_ action: EditorFindAction) { entries.append("find \(action)") }
    func toggleWrapLines() { entries.append("toggleWrapLines") }
    func openTab() { entries.append("openTab") }
    func closeTab() { entries.append("closeTab") }
    func closeWindow() { entries.append("closeWindow") }
    func closeAllWindows() { entries.append("closeAllWindows") }
    func reopenClosedTab() { entries.append("reopenClosedTab") }
    func newTerminal() { entries.append("newTerminal") }
    func newBrowserTab() { entries.append("newBrowserTab") }
    func newSimulatorTab() { entries.append("newSimulatorTab") }
    func openDiff() { entries.append("openDiff") }
    func openFiles() { entries.append("openFiles") }
    func openTasks() { entries.append("openTasks") }
    func openLocation() { entries.append("openLocation") }
    func reloadPage() { entries.append("reloadPage") }
    func reloadPageFromOrigin() { entries.append("reloadPageFromOrigin") }
    func copyPageURL() { entries.append("copyPageURL") }
    func openPageInDefaultBrowser() { entries.append("openPageInDefaultBrowser") }
    func toggleWebInspector() { entries.append("toggleWebInspector") }
    func togglePageNotes() { entries.append("togglePageNotes") }
    func openWorkItemSession() { entries.append("openWorkItemSession") }
    func insertWorkItemReference() { entries.append("insertWorkItemReference") }
    func toggleSidebar() { entries.append("toggleSidebar") }
    func toggleBottom() { entries.append("toggleBottom") }
    func toggleSide() { entries.append("toggleSide") }
    func focusRegion(_ direction: RegionDirection) { entries.append("focusRegion \(direction)") }
    func cycleTab(_ step: Int) { entries.append("cycleTab \(step)") }
    func goBack() { entries.append("goBack") }
    func goForward() { entries.append("goForward") }
    func cycleSession(_ step: Int) { entries.append("cycleSession \(step)") }
    func switchToSession(at index: Int) { entries.append("switchToSession \(index)") }
    func switchToSpace(at index: Int) { entries.append("switchToSpace \(index)") }
}

extension CommandContext {
    static let window = CommandContext(hasWindow: true)
    static let session = CommandContext(hasWindow: true, hasSession: true)
    static let browser = CommandContext(hasWindow: true, hasSession: true, browserFocused: true)
    static let editor = CommandContext(hasWindow: true, hasSession: true, editorFocused: true)
    static let agent = CommandContext(hasWindow: true, hasSession: true, agentFocused: true)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AppCommandRegistryTests {
    let registry = AppCommandRegistry.builtIn

    func command(_ id: String) throws -> AppCommand { try #require(registry.command(id)) }

    func enabled(in context: CommandContext) -> Set<String> {
        Set(registry.commands.filter { $0.isEnabled(context) }.map(\.id))
    }

    static let closeCommands: Set<String> = ["close-tab", "close-window", "close-all-windows"]
    static let sessionCommands: Set<String> = [
        "open-tab", "new-terminal", "new-browser-tab", "new-simulator-tab", "show-diff", "show-files", "toggle-bottom-region",
        "toggle-side-region", "next-tab", "previous-tab", "focus-region-left", "focus-region-right", "focus-region-up",
        "focus-region-down",
    ]

    // MARK: Menus

    @Test func theFileMenuKeepsItsItemsShortcutsAndDividers() {
        let groups = registry.menu(.file).map { $0.map { "\($0.title(.window)) \($0.shortcut?.displayText ?? "-")" } }
        #expect(groups == [["New Session… ⌘N", "New Window ⇧⌘N"], ["Add Host… ⇧⌘H"]])
    }

    @Test func theSessionMenuKeepsItsItemsShortcutsAndDividers() {
        let groups = registry.menu(.session).map { $0.map { "\($0.title(.session)) \($0.shortcut?.displayText ?? "-")" } }
        #expect(groups == [
            ["Command Palette… ⌘K", "Search Transcript… ⌘F", "Search Panel ⌘F", "Go to Line… ⌘L"],
            ["Rename Session… -", "Run Setup Again -", "Open… ⌘T", "New Terminal -", "New Browser Tab -", "New Simulator Tab -", "Show Diff ⌘D",
             "Show Files ⇧⌘E", "Show Tasks -"],
            ["Open Location ⌘L", "Reload Page ⌘R", "Reload Page Without Cache ⇧⌘R", "Copy Page URL ⇧⌘C", "Open Page in Default Browser ⌥⌘O",
             "Show Web Inspector ⌥⌘I", "Add Notes to Page -", "Start Session on Issue… -", "Insert Reference to Issue -"],
            ["Toggle Bottom Region ⌘J", "Toggle Side Region ⌥⌘S", "Focus Region to the Left ⌃⌘←", "Focus Region to the Right ⌃⌘→",
             "Focus Region Above ⌃⌘↑", "Focus Region Below ⌃⌘↓"],
            ["Next Tab ⌥⌘]", "Previous Tab ⌥⌘[", "Reopen Closed Tab ⇧⌘T"],
            ["Back ⌘[", "Forward ⌘]", "Next Session ⇧⌘]", "Previous Session ⇧⌘["],
            (1 ... 9).map { "Session \($0) ⌘\($0)" },
        ])
    }

    /// #1374: live only where the window's session can run its setup again.
    @Test func runSetupIsLiveOnlyWhereTheSessionCanRunIt() throws {
        let command = try command("run-setup")
        var context = CommandContext.session
        #expect(!command.isEnabled(context))
        context.canRunSetup = true
        #expect(command.isEnabled(context))
        #expect(!command.inPalette)
    }

    @Test func searchTranscriptIsLiveOnlyOnAnAgentTab() throws {
        let command = try command("search-transcript")
        let agent = CommandContext(hasWindow: true, hasSession: true, agentFocused: true)
        #expect(command.isEnabled(agent))
        #expect(!command.isEnabled(.session))
        #expect(!command.isEnabled(.browser))
        #expect(registry.activeShortcut(for: command, in: agent)?.displayText == "⌘F")
        #expect(registry.activeShortcut(for: command, in: .browser) == nil)
        #expect(!command.inPalette)
        let log = CommandLog()
        command.run(log)
        #expect(log.entries == ["searchTranscript"])
    }

    /// ⌘F in a focused panel tab with a search field (#1419): its search, never Find or Search Transcript; nowhere else.
    @Test func searchPanelIsLiveOnlyOnAPanelWithASearchField() throws {
        let command = try command("search-panel")
        var panel = CommandContext.session
        panel.panelSearchFocused = true
        #expect(command.isEnabled(panel))
        #expect(registry.activeShortcut(for: command, in: panel)?.displayText == "⌘F")
        for other in [CommandContext.session, .agent, .editor, .browser] {
            #expect(!command.isEnabled(other) && registry.activeShortcut(for: command, in: other) == nil)
        }
        #expect(try registry.activeShortcut(for: self.command("find"), in: panel) == nil)
        #expect(try registry.activeShortcut(for: self.command("search-transcript"), in: panel) == nil)
        #expect(!command.inPalette)
        let log = CommandLog()
        command.run(log)
        #expect(log.entries == ["searchPanel"])
    }

    /// ⌘L (#1171): Go to Line in a focused text preview, Open Location in a focused browser tab, neither elsewhere.
    @Test(arguments: [(CommandContext.editor, "go-to-line"), (.browser, "open-location"), (.session, ""), (.agent, "")])
    func commandLFollowsTheFocusedTab(context: CommandContext, live: String) throws {
        for id in ["go-to-line", "open-location"] {
            let command = try command(id)
            #expect(command.isEnabled(context) == (id == live), "\(id)")
            #expect((registry.activeShortcut(for: command, in: context) != nil) == (id == live), "\(id)")
        }
        #expect(try !command("go-to-line").inPalette, "typing : in the palette is its row")
        let log = CommandLog()
        try command("go-to-line").run(log)
        #expect(log.entries == ["goToLine"])
    }

    /// Edit ▸ Find's chords: an editor's find bar (#1171), or, but for replacing and the selection, a page's; ⌘F in an agent
    /// tab is Search Transcript.
    @Test func theFindMenuDrivesTheEditorsFindBar() throws {
        let groups = registry.menu(.find).map { $0.map { "\($0.title(.editor)) \($0.shortcut?.displayText ?? "-")" } }
        #expect(groups == [["Find… ⌘F", "Find and Replace… ⌥⌘F", "Find Next ⌘G", "Find Previous ⇧⌘G", "Use Selection for Find ⌘E"]])
        let ids = ["find", "find-and-replace", "find-next", "find-previous", "use-selection-for-find"]
        for id in ids {
            let command = try command(id)
            #expect(command.isEnabled(.editor) && !command.isEnabled(.agent) && !command.isEnabled(.browser) && !command.isEnabled(.session))
            let inPage = ["find", "find-next", "find-previous"].contains(id)
            var page = CommandContext.browser
            page.canFindInPage = true
            #expect(command.isEnabled(page) == inPage, "\(id)")
            #expect((registry.activeShortcut(for: command, in: page) != nil) == inPage, "\(id)")
            #expect(registry.activeShortcut(for: command, in: .editor) != nil)
            #expect(registry.activeShortcut(for: command, in: .agent) == nil)
            #expect(!command.inPalette)
        }
        #expect(registry.activeShortcut(for: try command("search-transcript"), in: .agent)?.displayText == "⌘F")
        let log = CommandLog()
        for id in ids { try command(id).run(log) }
        #expect(log.entries == ["find show", "find showReplace", "find next", "find previous", "find useSelection"])
    }

    /// View ▸ Wrap Lines (#1172): no shortcut (⌥⌘W is Close All), live only while a text preview has focus, checked as
    /// that tab wraps.
    @Test func wrapLinesTogglesTheFocusedPreviewsWrap() throws {
        let command = try command("wrap-lines")
        #expect(registry.menu(.view, in: .window).map { $0.map(\.id) } == [["toggle-sidebar"], ["wrap-lines"]])
        #expect(command.title(.session) == "Wrap Lines" && command.shortcut == nil && !command.inPalette)
        #expect(command.accessibilityID == "menu-wrap-lines")
        let wrapping = CommandContext(hasWindow: true, hasSession: true, previewWraps: true)
        let notWrapping = CommandContext(hasWindow: true, hasSession: true, previewWraps: false)
        #expect(command.isEnabled(wrapping) && command.isEnabled(notWrapping))
        #expect(!command.isEnabled(.session) && !command.isEnabled(.agent) && !command.isEnabled(.browser))
        #expect(command.isChecked?(wrapping) == true && command.isChecked?(notWrapping) == false)
        #expect(command.isChecked?(.session) == false)
        let log = CommandLog()
        command.run(log)
        #expect(log.entries == ["toggleWrapLines"])
    }

    /// View ▸ Show/Hide Sidebar (#1560): live in any window, session or not, named after what it would do.
    @Test func toggleSidebarNamesWhatItWouldDo() throws {
        let command = try command("toggle-sidebar")
        #expect(command.shortcut?.displayText == "⌃⌘S" && command.inPalette)
        #expect(command.isEnabled(.window) && command.isEnabled(.session) && !command.isEnabled(CommandContext()))
        var context = CommandContext.window
        #expect(command.title(context) == "Hide Sidebar")
        context.sidebarCollapsed = true
        #expect(command.title(context) == "Show Sidebar")
        let log = CommandLog()
        command.run(log)
        #expect(log.entries == ["toggleSidebar"])
    }

    /// A text preview is neither a browser nor an agent tab: ⌘F there is the find bar's, never Search Transcript's.
    @Test func anEditorShortcutCollidesOnlyWithScopesLiveInAnEditor() {
        func make(_ id: String, _ scope: ShortcutScope) -> AppCommand {
            AppCommand(id: id, title: id, shortcut: CommandShortcut("f"), shortcutScope: scope) { _ in }
        }
        #expect(throws: AppCommandRegistry.Conflict.self) {
            _ = try AppCommandRegistry([make("a", .editorFocused), make("b", .notBrowserFocused)])
        }
        #expect(throws: AppCommandRegistry.Conflict.self) { _ = try AppCommandRegistry([make("a", .always), make("b", .editorFocused)]) }
        #expect(throws: Never.self) { _ = try AppCommandRegistry([make("a", .editorFocused), make("b", .browserFocused)]) }
        #expect(throws: Never.self) { _ = try AppCommandRegistry([make("a", .editorFocused), make("b", .agentFocused)]) }
        #expect(registry.activeShortcut(for: registry.command("search-transcript")!, in: .editor) == nil)
    }

    /// An agent tab isn't a browser tab: one chord can't mean both there.
    @Test func anAgentShortcutCollidesWithANotBrowserOne() {
        func make(_ id: String, _ scope: ShortcutScope) -> AppCommand {
            AppCommand(id: id, title: id, shortcut: CommandShortcut("f"), shortcutScope: scope) { _ in }
        }
        #expect(throws: AppCommandRegistry.Conflict.self) {
            _ = try AppCommandRegistry([make("a", .agentFocused), make("b", .notBrowserFocused)])
        }
        #expect(throws: AppCommandRegistry.Conflict.self) {
            _ = try AppCommandRegistry([make("a", .notBrowserFocused), make("b", .agentFocused)])
        }
        #expect(throws: Never.self) { _ = try AppCommandRegistry([make("a", .agentFocused), make("b", .browserFocused)]) }
    }

    @Test func menuItemsKeepTheirAccessibilityIDs() throws {
        #expect(try command("command-palette").accessibilityID == "menu-command-palette")
        #expect(try command("new-simulator-tab").accessibilityID == "menu-new-simulator-tab")
        #expect(try command("rename-session").accessibilityID == "menu-rename-session")
        #expect(try command("toggle-web-inspector").accessibilityID == "menu-web-inspector")
    }

    // MARK: Enablement

    @Test func withNoWindowOnlyAppWideCommandsAreEnabled() {
        #expect(enabled(in: CommandContext()) == Self.closeCommands.union(["new-window", "add-host"]))
    }

    @Test func aWindowWithoutASessionEnablesNewSessionAndThePalette() {
        #expect(enabled(in: .window) == Self.closeCommands.union(["new-window", "add-host", "new-session", "command-palette", "toggle-sidebar"]))
    }

    @Test func aSessionEnablesItsCommandsButNotTheBrowsers() {
        let window = Self.closeCommands.union(["new-window", "add-host", "new-session", "command-palette", "toggle-sidebar"])
        #expect(enabled(in: .session) == window.union(Self.sessionCommands))
    }

    @Test func aFocusedBrowserEnablesThePageCommands() {
        let page: Set = ["open-location", "reload-page", "reload-page-from-origin", "copy-page-url"]
        #expect(enabled(in: .browser) == enabled(in: .session).union(page))
    }

    @Test func aFocusedEditorEnablesGoToLineAndFind() {
        #expect(enabled(in: .editor) == enabled(in: .session).union(
            ["go-to-line", "find", "find-and-replace", "find-next", "find-previous", "use-selection-for-find"]))
    }

    @Test func flagsGateTheirOwnCommands() throws {
        var context = CommandContext.browser
        context.canOpenPageExternally = true
        context.canToggleWebInspector = true
        context.canOpenTasks = true
        context.canRenameSession = true
        #expect(enabled(in: context).subtracting(enabled(in: .browser))
            == ["open-page-in-default-browser", "toggle-web-inspector", "show-tasks", "rename-session"])
    }

    /// #1617: the focused page's issue, by the same action as the toolbar's button; ⌘K finds it, no shortcut takes a key.
    @Test func theIssueCommandsFollowTheFocusedPage() throws {
        let start = try command("start-issue-session"), insert = try command("insert-issue-reference")
        let item = try WorkItemDraftsTests.item()
        var context = CommandContext.browser
        #expect(!start.isEnabled(context) && !insert.isEnabled(context))
        context.workItemOffer = .start(item)
        #expect(start.isEnabled(context) && !insert.isEnabled(context) && start.title(context) == "Start Session on #42…")
        context.workItemOffer = .show(item, SessionID(host: HostID(rawValue: "h"), local: "s"))
        #expect(start.title(context) == "Show Session on #42")
        context.workItemOffer = nil
        context.insertableWorkItem = item
        #expect(!start.isEnabled(context) && insert.isEnabled(context) && insert.title(context) == "Insert Reference to #42")
        #expect(start.inPalette && insert.inPalette && start.shortcut == nil && insert.shortcut == nil)
        let log = CommandLog()
        start.run(log)
        insert.run(log)
        #expect(log.entries == ["openWorkItemSession", "insertWorkItemReference"])
    }

    @Test func theWebInspectorTitleFollowsTheFocusedTab() throws {
        var context = CommandContext.browser
        #expect(try command("toggle-web-inspector").title(context) == "Show Web Inspector")
        context.webInspectorTitle = "Hide Web Inspector"
        #expect(try command("toggle-web-inspector").title(context) == "Hide Web Inspector")
    }

    @Test func navigationCommandsFollowTheirFlags() {
        let navigation: Set = ["go-back", "go-forward", "next-session", "previous-session"]
        #expect(enabled(in: .session).isDisjoint(with: navigation))
        var context = CommandContext.session
        context.canGoBack = true
        #expect(enabled(in: context).intersection(navigation) == ["go-back"])
        context.canGoForward = true
        #expect(enabled(in: context).intersection(navigation) == ["go-back", "go-forward"])
        context.canCycleSessions = true
        #expect(enabled(in: context).intersection(navigation) == navigation)
        // Back and forward also work from a window showing nothing (an archive landed nowhere, a project page).
        var bare = CommandContext.window
        bare.canGoBack = true
        #expect(enabled(in: bare).contains("go-back"))
    }

    @Test func quickSwitchNamesTheSidebarsSessionsAndDisablesTheRest() throws {
        var context = CommandContext.window
        context.quickSwitchNames = ["Fix login", "Docs"]
        #expect(try command("switch-session-1").title(context) == "Fix login")
        #expect(try command("switch-session-2").isEnabled(context))
        #expect(try command("switch-session-3").title(context) == "Session 3")
        #expect(try !command("switch-session-3").isEnabled(context))
    }

    /// #1581: ⌃1–9 show a space by position. Without one there no menu item holds the key: a terminal gets it.
    @Test func controlDigitsShowTheSpacesThereAre() throws {
        var context = CommandContext.window
        #expect(registry.menu(.view, in: context).map { $0.map(\.id) } == [["toggle-sidebar"], ["wrap-lines"]])
        context.spaceNames = ["Home", "Work"]
        let items = try #require(registry.menu(.view, in: context).dropFirst().first)
        #expect(items.map { "\($0.title(context)) \($0.shortcut?.displayText ?? "-")" } == ["Show “Home” ⌃1", "Show “Work” ⌃2"])
        let log = CommandLog()
        items.last?.run(log)
        #expect(log.entries == ["switchToSpace 1"])
        #expect(items.allSatisfy { !$0.inPalette }, "the palette has its own Spaces section")
        #expect(registry.menu(.view).joined().filter(\.hidesWhenUnavailable).count == 9)
        context.unsupported = Set(registry.commands.map(\.id))
        #expect(registry.menu(.view, in: context).joined().allSatisfy { !$0.hidesWhenUnavailable })
    }

    // MARK: Shortcuts

    /// #1535: one ⌘T whatever has focus; New Terminal and New Browser Tab keep no shortcut.
    @Test(arguments: [CommandContext.session, .browser, .editor, .agent])
    func commandTIsOpenEverywhere(context: CommandContext) throws {
        #expect(registry.activeShortcut(for: try command("open-tab"), in: context)?.displayText == "⌘T")
        #expect(try command("open-tab").isEnabled(context))
        for id in ["new-terminal", "new-browser-tab"] { #expect(registry.activeShortcut(for: try command(id), in: context) == nil) }
        #expect(try !command("open-tab").isEnabled(.window))
        #expect(try !command("open-tab").inPalette, "the palette has its own Open… row")
    }

    /// #1535: ⌘W is live in every window (Settings has no session): the target picks the tab or the window.
    @Test func theCloseCommandsNameWhatTheyClose() throws {
        let close = registry.menu(.close).map { $0.map { "\($0.title(.session)) \($0.shortcut?.displayText ?? "-")" } }
        #expect(close == [["Close Tab ⌘W", "Close Window ⇧⌘W", "Close All Windows ⌥⌘W"]])
        #expect(try command("close-tab").title(CommandContext()) == "Close")
        for id in ["close-tab", "close-window", "close-all-windows"] {
            #expect(try command(id).isEnabled(CommandContext()) && !command(id).inPalette)
        }
        let log = CommandLog()
        for id in ["open-tab", "close-tab", "close-window", "close-all-windows", "reopen-closed-tab"] { try command(id).run(log) }
        #expect(log.entries == ["openTab", "closeTab", "closeWindow", "closeAllWindows", "reopenClosedTab"])
    }

    @Test func reopenIsLiveOnlyWithAClosedTab() throws {
        var context = CommandContext.session
        #expect(try !command("reopen-closed-tab").isEnabled(context))
        context.canReopenTab = true
        #expect(try command("reopen-closed-tab").isEnabled(context))
    }

    @Test(arguments: [CommandContext(), .window, .session, .browser, .editor, .agent])
    func noTwoCommandsShareAShortcutInAFocusScope(context: CommandContext) {
        let active = registry.commands.compactMap { registry.activeShortcut(for: $0, in: context) }
        #expect(active.count == Set(active).count)
        #expect(!active.isEmpty)
    }

    @Test func registeringAClashingShortcutIsRefused() throws {
        var registry = registry
        let clash = AppCommand(id: "plugin-thing", title: "Thing", shortcut: CommandShortcut("d")) { _ in }
        #expect(throws: AppCommandRegistry.Conflict.shortcut(CommandShortcut("d"), "plugin-thing", "show-diff")) {
            try registry.register(clash)
        }
        #expect(registry.command("plugin-thing") == nil)
    }

    @Test func aShortcutInADisjointFocusScopeIsNoClash() throws {
        var registry = registry
        let page = AppCommand(id: "page-thing", title: "Thing", shortcut: CommandShortcut("j"), shortcutScope: .browserFocused) { _ in }
        #expect(throws: AppCommandRegistry.Conflict.self) { try registry.register(page) }  // ⌘J is always Toggle Bottom Region
        let free = AppCommand(id: "page-free", title: "Free", shortcut: CommandShortcut("t", [.command, .option]),
                              shortcutScope: .browserFocused) { _ in }
        try registry.register(free)
        let other = AppCommand(id: "other-free", title: "Other", shortcut: CommandShortcut("t", [.command, .option]),
                               shortcutScope: .notBrowserFocused) { _ in }
        try registry.register(other)
        #expect(registry.command("other-free") != nil)
    }

    @Test func registeringADuplicateIDIsRefused() {
        var registry = registry
        #expect(throws: AppCommandRegistry.Conflict.duplicateID("show-diff")) {
            try registry.register(AppCommand(id: "show-diff", title: "Again") { _ in })
        }
    }

    @Test func aRegisteredCommandJoinsItsMenuGroup() throws {
        var registry = registry
        try registry.register(AppCommand(id: "late", title: "Late", menu: MenuPlacement(.file, group: 1)) { _ in })
        #expect(registry.menu(.file).last?.map(\.id) == ["add-host", "late"])
    }

    @Test func theKeyboardShortcutCarriesKeyAndEveryModifier() {
        let shortcut = CommandShortcut("x", [.control, .option, .shift, .command]).keyboardShortcut
        #expect(shortcut.key == KeyEquivalent("x"))
        #expect(shortcut.modifiers == [.control, .option, .shift, .command])
        #expect(CommandShortcut("]", [.command, .shift]).keyboardShortcut.modifiers == [.command, .shift])
    }

    @Test func aCommandWithoutAnEnablementRuleIsAlwaysEnabled() {
        #expect(AppCommand(id: "x", title: "X", run: { _ in }).isEnabled(CommandContext()))
    }

    @Test func theDisplayTextOrdersModifiersLikeMenus() {
        #expect(CommandShortcut("x", [.control, .option, .shift, .command]).displayText == "⌃⌥⇧⌘X")
    }

    // MARK: Running

    @Test func eachCommandRunsItsAction() throws {
        let log = CommandLog()
        for id in ["new-session", "new-window", "add-host", "command-palette", "next-tab", "previous-tab", "go-back", "go-forward",
                   "next-session", "previous-session", "switch-session-4"] {
            try command(id).run(log)
        }
        #expect(log.entries == ["newSession", "newWindow", "addHost", "toggleCommandPalette", "cycleTab 1", "cycleTab -1",
                                "goBack", "goForward", "cycleSession 1", "cycleSession -1", "switchToSession 3"])
    }

    /// #1502: each arrow asks for its own direction.
    @Test func theFocusCommandsGoTheirArrowsWay() throws {
        let log = CommandLog()
        for way in ["left", "right", "up", "down"] { try command("focus-region-\(way)").run(log) }
        #expect(log.entries == ["focusRegion left", "focusRegion right", "focusRegion up", "focusRegion down"])
    }

    @Test func everyCommandRunsSomething() {
        let log = CommandLog()
        for command in registry.commands { command.run(log) }
        #expect(log.entries.count == registry.commands.count)
        #expect(Set(log.entries).count == log.entries.count)
    }
}
