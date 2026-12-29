import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A key chord: a key and its modifiers, platform-free. The one shortcut form menus, the palette and (later) user
/// overrides (#369) read.
public struct CommandShortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1 << 0)
        public static let shift = Modifiers(rawValue: 1 << 1)
        public static let option = Modifiers(rawValue: 1 << 2)
        public static let control = Modifiers(rawValue: 1 << 3)
    }

    /// Lowercase for letters (shift is a modifier, never an uppercase key).
    public let key: Character
    public let modifiers: Modifiers

    public init(_ key: Character, _ modifiers: Modifiers = .command) {
        self.key = key
        self.modifiers = modifiers
    }

    public init(arrow key: KeyEquivalent, _ modifiers: Modifiers) { self.init(key.character, modifiers) }

    private static let arrowMarks: [Character: String] = [
        KeyEquivalent.leftArrow.character: "←", KeyEquivalent.rightArrow.character: "→",
        KeyEquivalent.upArrow.character: "↑", KeyEquivalent.downArrow.character: "↓",
    ]

    /// Menu order: ⌃⌥⇧⌘ then the key, uppercased.
    public var displayText: String {
        let marks: [(Modifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        return marks.filter { modifiers.contains($0.0) }.map(\.1).joined() + (Self.arrowMarks[key] ?? String(key).uppercased())
    }

    public var keyboardShortcut: KeyboardShortcut {
        var flags: EventModifiers = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return KeyboardShortcut(KeyEquivalent(key), modifiers: flags)
    }
}

/// When a command's shortcut is live: ⌘L is Open Location in a browser tab, Go to Line in a text preview (#1171).
public enum ShortcutScope: Hashable, Sendable {
    case always, browserFocused, notBrowserFocused, agentFocused, editorFocused, panelSearchFocused, editorOrBrowserFocused

    /// What can have focus in a window: one at a time.
    private enum Focus: CaseIterable { case browser, agent, editor, panelSearch, other }

    public func applies(in context: CommandContext) -> Bool {
        switch self {
        case .always: true
        case .browserFocused: context.browserFocused
        case .notBrowserFocused: !context.browserFocused
        case .agentFocused: context.agentFocused
        case .editorFocused: context.editorFocused
        case .panelSearchFocused: context.panelSearchFocused
        case .editorOrBrowserFocused: context.editorFocused || context.browserFocused
        }
    }

    private var focuses: Set<Focus> {
        switch self {
        case .always: Set(Focus.allCases)
        case .browserFocused: [.browser]
        case .notBrowserFocused: [.agent, .editor, .panelSearch, .other]
        case .agentFocused: [.agent]
        case .editorFocused: [.editor]
        case .panelSearchFocused: [.panelSearch]
        case .editorOrBrowserFocused: [.editor, .browser]
        }
    }

    /// Some context has both live (an agent or editor tab is not a browser tab, so each is live with `.notBrowserFocused`).
    func overlaps(_ other: ShortcutScope) -> Bool {
        !focuses.isDisjoint(with: other.focuses)
    }
}

/// What the focused window offers right now (no window: all false). Commands decide enablement and titles from it.
public struct CommandContext: Hashable, Sendable {
    public var hasWindow: Bool
    public var hasSession: Bool
    public var browserFocused: Bool
    /// An agent tab has focus (⌘F searches its transcript).
    public var agentFocused: Bool
    /// A text preview's editor tab has focus (⌘L goes to a line, ⌘F is its find bar).
    public var editorFocused: Bool
    /// A panel tab whose toolbar has a search field has focus (⌘F focuses that field, #1419).
    public var panelSearchFocused = false
    /// The focused browser tab shows a page its daemon can search (⌘F is its find bar).
    public var canFindInPage = false
    /// A text preview tab has focus: whether it wraps its lines (View ▸ Wrap Lines, #1172); nil = none has.
    public var previewWraps: Bool?
    public var canOpenPageExternally: Bool
    public var canToggleWebInspector: Bool
    /// The session has an agent whose provider runs background tasks (the Tasks tab, #865).
    public var canOpenTasks: Bool
    /// The window's session can be renamed (not archived, workspace present).
    public var canRenameSession: Bool
    /// The window's session can run its worktree setup again (#1374, `DaemonStore.canRunSetup`).
    public var canRunSetup = false
    /// This window closed a tab of its session that can open again (#1535).
    public var canReopenTab = false
    /// The window's sidebar is hidden (#1560): names View ▸ Show/Hide Sidebar.
    public var sidebarCollapsed = false
    /// "Show/Hide Web Inspector" for the focused tab; nil = the default title.
    public var webInspectorTitle: String?
    /// What notes mode offers the focused browser (#1646) or simulator tab (#1648); nil: no such tab, or its daemon keeps none.
    public var pageNotes: PageNotesOffer?
    /// What the focused browser tab's issue page offers (#1617), and the issue itself; nil = no issue page, or (the offer)
    /// its own session's.
    public var workItemOffer: WorkItemOffer?
    public var insertableWorkItem: WorkItem?
    /// Back / Forward have a visited selection to go to (#367).
    public var canGoBack: Bool
    public var canGoForward: Bool
    /// ⇧⌘[ / ⇧⌘] have another session to show.
    public var canCycleSessions: Bool
    /// ⌘1–9's sessions, as the sidebar shows them.
    public var quickSwitchNames: [String]
    /// ⌃1–9's spaces (#1581), as the strip shows them; empty with fewer than two.
    public var spaceNames: [String] = []
    /// The ids of commands this app can't run at all (#1082, iOS: no browser, no panels): disabled whatever their rule.
    public var unsupported: Set<String> = []

    public init(
        hasWindow: Bool = false, hasSession: Bool = false, browserFocused: Bool = false, canOpenPageExternally: Bool = false, canToggleWebInspector: Bool = false, webInspectorTitle: String? = nil,
        quickSwitchNames: [String] = [], canOpenTasks: Bool = false, canRenameSession: Bool = false,
        canGoBack: Bool = false, canGoForward: Bool = false, canCycleSessions: Bool = false, agentFocused: Bool = false,
        editorFocused: Bool = false, previewWraps: Bool? = nil
    ) {
        self.hasWindow = hasWindow
        self.hasSession = hasSession
        self.browserFocused = browserFocused
        self.canOpenPageExternally = canOpenPageExternally
        self.canToggleWebInspector = canToggleWebInspector
        self.canOpenTasks = canOpenTasks
        self.canRenameSession = canRenameSession
        self.webInspectorTitle = webInspectorTitle
        self.quickSwitchNames = quickSwitchNames
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.canCycleSessions = canCycleSessions
        self.agentFocused = agentFocused
        self.editorFocused = editorFocused
        self.previewWraps = previewWraps
    }
}

/// What commands act on: the app and its focused window. Each app conforms once (Mac: `MacCommandTarget`).
@MainActor public protocol AppCommandTarget: AnyObject {
    func newSession()
    /// The page a command opens inside the palette instead of running (New Session, #866); nil runs it.
    func palettePage(forCommand id: String) -> PalettePage?
    func newWindow()
    func addHost()
    func toggleCommandPalette()
    /// Opens the palette on the Rename Session step for the window's session (#867).
    func renameSession()
    /// Runs the window's session's worktree setup again (#1374).
    func runSetup()
    /// Opens the palette scoped to the focused agent's transcript.
    func searchTranscript()
    /// Focuses the focused panel tab's search field (#1419).
    func searchPanel()
    /// Opens the palette on `:` for the focused text preview (#1171).
    func goToLine()
    /// Drives the focused text preview's find bar (#1171).
    func find(_ action: EditorFindAction)
    /// View ▸ Wrap Lines: flips the focused text preview's wrap (#1172).
    func toggleWrapLines()
    /// Open… aimed at the focused region (#1535).
    func openTab()
    /// ⌘W (#1535): the focused region's shown tab, or the key window where there is none.
    func closeTab()
    func closeWindow()
    func closeAllWindows()
    /// The last tab this window closed in its session, where it was (#1535).
    func reopenClosedTab()
    func newTerminal()
    func newBrowserTab()
    func newSimulatorTab()
    func openDiff()
    func openFiles()
    func openTasks()
    func openLocation()
    func reloadPage()
    /// Reload without the cache.
    func reloadPageFromOrigin()
    func copyPageURL()
    func openPageInDefaultBrowser()
    func toggleWebInspector()
    /// Opens or closes notes mode in the focused browser or simulator tab (#1646, #1648).
    func togglePageNotes()
    /// Start or Show Session for the focused browser tab's issue, and its reference into the message field (#1617).
    func openWorkItemSession()
    func insertWorkItemReference()
    /// Shows or hides the window's sidebar (#1560).
    func toggleSidebar()
    func toggleBottom()
    func toggleSide()
    /// Moves keyboard focus to the region beside the focused one (#1502).
    func focusRegion(_ direction: RegionDirection)
    func cycleTab(_ step: Int)
    /// Back / Forward through the sessions and project pages this window visited (#367).
    func goBack()
    func goForward()
    /// The previous (-1) / next (1) session in the sidebar's order, wrapping.
    func cycleSession(_ step: Int)
    func switchToSession(at index: Int)
    /// Shows the window's nth space (#1581).
    func switchToSpace(at index: Int)
}

/// The app menus commands render in.
public enum AppMenu: Hashable, Sendable {
    /// File's new-item group.
    case file
    /// File's Close group (#1535), in place of the system's Close.
    case close
    case session
    /// Edit ▸ Find (#1171): the app has no stock text-editing commands.
    case find
    /// View (#1172: Wrap Lines).
    case view
}

/// What Edit ▸ Find asks of an editor's find bar (#1171) or a page's (`show`, `next`, `previous`); each host maps it to its own (Mac: `NSTextFinder.Action`).
public enum EditorFindAction: Hashable, Sendable {
    case show, showReplace, next, previous, useSelection

    /// A page's find bar has it too: nothing is replaced there, and its selection stays the page's.
    var worksInPage: Bool { self != .showReplace && self != .useSelection }
}

/// A menu and the divider-separated group within it (groups in ascending order, commands in registration order).
public struct MenuPlacement: Hashable, Sendable {
    public let menu: AppMenu
    public let group: Int

    public init(_ menu: AppMenu, group: Int) {
        self.menu = menu
        self.group = group
    }
}

/// One app command: the menus and the palette's Commands section both render it.
public struct AppCommand: Identifiable, Sendable {
    public let id: String
    public let title: @Sendable (CommandContext) -> String
    public let keywords: [String]
    public let symbol: String?
    public let shortcut: CommandShortcut?
    public let shortcutScope: ShortcutScope
    public let menu: MenuPlacement?
    /// Listed in the palette's Commands section.
    public let inPalette: Bool
    /// The menu item's id (UI tests).
    public let accessibilityID: String?
    public let isEnabled: @Sendable (CommandContext) -> Bool
    /// A checkmark item (menus render a toggle); nil = a plain item.
    public let isChecked: (@Sendable (CommandContext) -> Bool)?
    public let run: @MainActor @Sendable (any AppCommandTarget) -> Void
    /// No menu item at all while it can't run (#1581), so its shortcut stays with what has focus (⌃1 in a terminal).
    public var hidesWhenUnavailable = false

    /// Whether it runs in `context`: the app supports it and its own rule allows it now. Menus, key commands and the
    /// palette read this, never `isEnabled` alone.
    public func isAvailable(in context: CommandContext) -> Bool {
        !context.unsupported.contains(id) && isEnabled(context)
    }

    public init(
        id: String, title: @escaping @Sendable (CommandContext) -> String, keywords: [String] = [], symbol: String? = nil,
        shortcut: CommandShortcut? = nil, shortcutScope: ShortcutScope = .always, menu: MenuPlacement? = nil,
        inPalette: Bool = true, accessibilityID: String? = nil,
        isEnabled: @escaping @Sendable (CommandContext) -> Bool = { _ in true },
        isChecked: (@Sendable (CommandContext) -> Bool)? = nil,
        run: @escaping @MainActor @Sendable (any AppCommandTarget) -> Void
    ) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.symbol = symbol
        self.shortcut = shortcut
        self.shortcutScope = shortcutScope
        self.menu = menu
        self.inPalette = inPalette
        self.accessibilityID = accessibilityID
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.run = run
    }

    /// A command with a fixed title.
    public init(
        id: String, title: String, keywords: [String] = [], symbol: String? = nil, shortcut: CommandShortcut? = nil,
        shortcutScope: ShortcutScope = .always, menu: MenuPlacement? = nil, inPalette: Bool = true,
        accessibilityID: String? = nil, isEnabled: @escaping @Sendable (CommandContext) -> Bool = { _ in true },
        isChecked: (@Sendable (CommandContext) -> Bool)? = nil,
        run: @escaping @MainActor @Sendable (any AppCommandTarget) -> Void
    ) {
        self.init(
            id: id, title: { _ in title }, keywords: keywords, symbol: symbol, shortcut: shortcut, shortcutScope: shortcutScope,
            menu: menu, inPalette: inPalette, accessibilityID: accessibilityID, isEnabled: isEnabled, isChecked: isChecked, run: run)
    }
}

/// Every app command, one source for menus and the palette (#864). Registering refuses a taken id and a shortcut some
/// focus scope would already give another command.
public struct AppCommandRegistry: Sendable {
    public enum Conflict: Error, Equatable {
        case duplicateID(String)
        /// The shortcut, the refused command's id, the holder's.
        case shortcut(CommandShortcut, String, String)
    }

    public private(set) var commands: [AppCommand] = []

    public init(_ commands: [AppCommand] = []) throws {
        for command in commands { try register(command) }
    }

    public mutating func register(_ command: AppCommand) throws(Conflict) {
        if self.command(command.id) != nil { throw .duplicateID(command.id) }
        if let shortcut = command.shortcut, let holder = commands.first(where: {
            $0.shortcut == shortcut && $0.shortcutScope.overlaps(command.shortcutScope)
        }) {
            throw .shortcut(shortcut, command.id, holder.id)
        }
        commands.append(command)
    }

    public func command(_ id: String) -> AppCommand? { commands.first { $0.id == id } }

    /// `menu`'s commands in divider-separated groups.
    public func menu(_ menu: AppMenu) -> [[AppCommand]] {
        let placed = commands.filter { $0.menu?.menu == menu }
        let groups = Set(placed.compactMap(\.menu?.group)).sorted()
        return groups.map { group in placed.filter { $0.menu?.group == group } }
    }

    /// `menu`'s commands as `context` shows them: without the unavailable ones that hide, or the groups left empty.
    public func menu(_ menu: AppMenu, in context: CommandContext) -> [[AppCommand]] {
        self.menu(menu).map { $0.filter { !$0.hidesWhenUnavailable || $0.isAvailable(in: context) } }.filter { !$0.isEmpty }
    }

    /// The shortcut `command` answers to in `context` (nil when its scope isn't live).
    public func activeShortcut(for command: AppCommand, in context: CommandContext) -> CommandShortcut? {
        command.shortcutScope.applies(in: context) ? command.shortcut : nil
    }
}

public extension AppCommandTarget {
    func palettePage(forCommand id: String) -> PalettePage? { nil }
}
