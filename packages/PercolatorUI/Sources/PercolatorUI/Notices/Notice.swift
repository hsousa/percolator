import Foundation
import PercolatorClient

/// Every notice the apps show as a card (#1513). The raw value is the card's accessibility id; the declaration order
/// breaks ties between notices of one severity and level (`NoticeArrangement`). A new notice adds a case here.
public enum NoticeKind: String, CaseIterable, Sendable {
    // Window: This Mac.
    case connection = "connection-banner"
    case personUnverified = "person-unverified-banner"
    case daemonRestart = "daemon-restart-notice"
    case vmScreenRun = "vm-screen-run-banner"
    // Host: the one the window shows.
    case databaseProblem = "database-problem-notice"
    case hostIDConflict = "host-id-conflict"
    /// The host waits to restart and holds new prompts, for a client that can't control its daemon (iOS).
    case daemonHolding = "daemon-holding-notice"
    // Session.
    case trust = "trust-banner"
    /// The same without a review, for a client that has none (iOS).
    case trustReadOnly = "trust-notice"
    // Region: inside a tab's surface.
    case providerUnavailable = "provider-unavailable-banner"
    case startError = "composer-start-error-notice"
    case modelProblem = "model-problem-banner"
    case limit = "limit-banner"
    case terminalExited = "terminal-exited-notice"
    case terminalRestored = "terminal-restored-notice"
    case browserSiteData = "browser-clear-notice"
    case browserNotes = "browser-notes-notice"
    case preview = "preview-notice"
    case filesRoot = "files-tree-notice"
    case panelRun = "panel-run-error"
    case panelAction = "panel-notice"
    case mergeQueue = "merge-queue-notice"

    /// What a notice is about; the wider one wins between equal severities.
    public enum Level: Int, Comparable, Sendable {
        case window, host, session, region
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var level: Level {
        switch self {
        case .connection, .personUnverified, .daemonRestart, .vmScreenRun: .window
        case .databaseProblem, .hostIDConflict, .daemonHolding: .host
        case .trust, .trustReadOnly: .session
        case .providerUnavailable, .startError, .modelProblem, .limit, .terminalExited, .terminalRestored, .browserSiteData, .browserNotes,
             .preview, .filesRoot, .panelRun, .panelAction, .mergeQueue: .region
        }
    }
}

/// What a notice card says and offers (#1513). Pure: a feature declares one, `NoticeArrangement` decides whether and
/// where it shows among others, `NoticeStack` draws it.
public struct Notice: Equatable, Sendable, Identifiable {
    public enum Severity: Int, Comparable, Sendable {
        case info, warning, error
        public static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    public enum SymbolTint: Equatable, Sendable { case secondary, success }

    /// A line under the title.
    public struct Detail: Equatable, Sendable {
        public var text: String
        public var id: String?
        /// Reads as a failure (what an action answered).
        public var isError: Bool
        /// One line, cut in the middle (a list of paths).
        public var isOneLine: Bool

        public init(_ text: String, id: String? = nil, isError: Bool = false, isOneLine: Bool = false) {
            self.text = text
            self.id = id
            self.isError = isError
            self.isOneLine = isOneLine
        }
    }

    /// A button, or a menu when it has `choices`. `id` is its accessibility id and what `NoticeItem.perform` gets.
    public struct Action: Equatable, Sendable, Identifiable {
        public struct Choice: Equatable, Sendable, Identifiable {
            public var id: String
            public var value: String
            public var title: String
            /// Ends or removes something.
            public var isDestructive: Bool

            public init(id: String, value: String, title: String, isDestructive: Bool = false) {
                self.id = id
                self.value = value
                self.title = title
                self.isDestructive = isDestructive
            }
        }

        public var id: String
        public var title: String
        /// Drawn bare (no bezel) in place of the title, which stays its tooltip (without `help`) and accessibility label.
        public var symbol: String?
        public var help: String?
        public var choices: [Choice]?
        /// Lines above a menu's choices, not to be picked.
        public var notes: [String]
        public var isDisabled: Bool
        /// Its request is under way: a spinner in place of the title.
        public var isBusy: Bool
        /// Ends or removes something.
        public var isDestructive: Bool

        public init(
            id: String, title: String, symbol: String? = nil, help: String? = nil, choices: [Choice]? = nil, notes: [String] = [],
            isDisabled: Bool = false, isBusy: Bool = false, isDestructive: Bool = false
        ) {
            self.id = id
            self.title = title
            self.symbol = symbol
            self.help = help
            self.choices = choices
            self.notes = notes
            self.isDisabled = isDisabled
            self.isBusy = isBusy
            self.isDestructive = isDestructive
        }
    }

    public var kind: NoticeKind
    public var severity: Severity
    /// The host it is about; an unreachable host's connection notice hides that host's others. Nil inside a region,
    /// whose host is the window's (`\.hidesHostNotices`).
    public var host: HostRef?
    /// Replaces the severity's own symbol.
    public var symbol: String?
    /// Replaces the severity's own colour: something that is just going on.
    public var symbolTint: SymbolTint?
    /// What VoiceOver reads for the symbol, in place of the severity.
    public var symbolLabel: String?
    public var title: String
    public var titleID: String?
    public var titleHelp: String?
    /// Words from outside (an error, a program): cut after these lines, whole in the tooltip.
    public var titleLines: Int?
    public var details: [Detail]
    /// Something under way: a spinner in place of the symbol.
    public var showsProgress: Bool
    public var actions: [Action]
    /// Something that happened, not something still true: it can be dismissed. Conditions stay until resolved.
    public var isEvent: Bool
    public var dismissID: String
    /// Long output shown on demand.
    public var disclosure: String?
    /// Tells one event from the next of its kind, for the time it has been read.
    public var occurrence: String

    public var id: NoticeKind { kind }

    public init(
        _ kind: NoticeKind, _ severity: Severity, host: HostRef? = nil, symbol: String? = nil, symbolTint: SymbolTint? = nil,
        symbolLabel: String? = nil, title: String, titleID: String? = nil,
        titleHelp: String? = nil, titleLines: Int? = nil, details: [Detail] = [], showsProgress: Bool = false, actions: [Action] = [], isEvent: Bool = false,
        dismissID: String? = nil, disclosure: String? = nil, occurrence: String = ""
    ) {
        self.kind = kind
        self.severity = severity
        self.host = host
        self.symbol = symbol
        self.symbolTint = symbolTint
        self.symbolLabel = symbolLabel
        self.title = title
        self.titleID = titleID
        self.titleHelp = titleHelp ?? (titleLines == nil ? nil : title)
        self.titleLines = titleLines
        self.details = details
        self.showsProgress = showsProgress
        self.actions = actions
        self.isEvent = isEvent
        self.dismissID = dismissID ?? "\(kind.rawValue)-dismiss"
        self.disclosure = disclosure
        self.occurrence = occurrence
    }

    /// Under way with nothing for the person to do: shown only once it lasts (`NoticeTimer`), so a short drop moves nothing.
    public var waitsToShow: Bool { showsProgress && actions.isEmpty }

    /// Information about something that happened, with nothing to do about it, leaves by itself.
    public var leavesByItself: Bool { isEvent && severity == .info && actions.isEmpty }
}

/// Which of the notices competing for one place show, and in what order (#1513): THE clash rule of both apps.
public struct NoticeArrangement: Equatable, Sendable {
    /// The one that shows, then those behind "N more".
    public let notices: [Notice]
    /// The hosts whose connection notice shows: their other notices are hidden, inside the regions too.
    public let unreachableHosts: Set<HostRef>

    public var top: Notice? { notices.first }
    public var moreCount: Int { max(notices.count - 1, 0) }

    /// `settled`: the kinds a progress notice may show for (`NoticeTimer.settled`).
    public init(_ all: [Notice], settled: Set<NoticeKind>) {
        let shown = all.filter { !$0.waitsToShow || settled.contains($0.kind) }
        let unreachable = Set(shown.filter { $0.kind == .connection }.compactMap(\.host))
        unreachableHosts = unreachable
        notices = shown
            .filter { notice in notice.kind == .connection || !(notice.host.map(unreachable.contains) ?? false) }
            .sorted { Self.rank($0) < Self.rank($1) }
    }

    private static func rank(_ notice: Notice) -> (Int, Int, Int) {
        (-notice.severity.rawValue, notice.kind.level.rawValue, NoticeKind.allCases.firstIndex(of: notice.kind) ?? 0)
    }

    /// The notices drawn: all of them expanded, else the top one.
    public func drawn(expanded: Bool) -> [Notice] { expanded ? notices : Array(notices.prefix(1)) }
}
