import Foundation
import PercolatorClient
import PercolatorProtocol

/// A fixed section of the palette's root. Instant sections come first by `order`, then async ones (daemon results,
/// `isAsync`) by `order`: whatever matches best, sections never reorder.
public struct PaletteSection: Hashable, Sendable {
    public let id: String
    public let title: String
    public let order: Int
    public let isAsync: Bool

    public init(id: String, title: String, order: Int, isAsync: Bool = false) {
        self.id = id
        self.title = title
        self.order = order
        self.isAsync = isAsync
    }

    /// The empty state's first section: the client's recent picks (`PaletteRecents`) that a plugin still offers.
    public static let recent = PaletteSection(id: "recent", title: String(localized: "Recent", bundle: #bundle), order: Int.min)
}

/// What ⇥ narrows the palette to: only `sections` show (all their items for an empty query), with a chip in the field.
public struct PaletteScope: Hashable, Sendable {
    public let id: String
    public let title: String
    public let sections: [String]
    /// Inside it ⇥ cycles `PaletteContext.destination` (a chip in the field): its rows open tabs (#1428).
    public let cyclesDestination: Bool

    public init(id: String, title: String, sections: [String], cyclesDestination: Bool = false) {
        self.id = id
        self.title = title
        self.sections = sections
        self.cyclesDestination = cyclesDestination
    }
}

/// Where Open… puts a tab (#1428): Auto = `SessionLayout.openingRegion`'s choice, else that region.
public enum PaletteDestination: String, CaseIterable, Hashable, Sendable {
    case auto, main, side, bottom

    /// The chip naming `region` (a region's +, #1509).
    public init(region: LayoutRegion) {
        switch region {
        case .main: self = .main
        case .side: self = .side
        case .bottom: self = .bottom
        }
    }

    public var region: LayoutRegion? {
        switch self {
        case .auto: nil
        case .main: .main
        case .side: .side
        case .bottom: .bottom
        }
    }

    public var title: String {
        switch self {
        case .auto: String(localized: "Auto", bundle: #bundle)
        case .main: String(localized: "Main", bundle: #bundle)
        case .side: String(localized: "Side", bundle: #bundle)
        case .bottom: String(localized: "Bottom", bundle: #bundle)
        }
    }

    /// The chip's SF Symbol (#1489): where the tab lands; Auto = a split, the layout decides.
    public var symbol: String {
        switch self {
        case .auto: "rectangle.split.2x1"
        case .main: "rectangle.inset.filled"
        case .side: "sidebar.right"
        case .bottom: "rectangle.bottomthird.inset.filled"
        }
    }

    /// The one ⇥ (or a chip tap) moves to, wrapping. Never Auto: whoever changes the place is naming one.
    public var next: PaletteDestination {
        switch self {
        case .auto, .bottom: .main
        case .main: .side
        case .side: .bottom
        }
    }
}

/// The region the selected Open… row's tab lands in, for the window behind the palette to mark.
public struct PaletteLanding: Equatable, Sendable {
    public let region: LayoutRegion
    /// The person changed the place in this palette (⇥, the chip): marked as strongly as a tab drag, subtly before that.
    public let isPicked: Bool

    public init(region: LayoutRegion, isPicked: Bool) {
        self.region = region
        self.isPicked = isPicked
    }
}

/// Which daemons the palette asks: one host (the window's by default) or every connected one (fan-out).
public enum PaletteHostScope: Hashable, Sendable {
    case host(HostRef)
    case all
}

/// A host the palette can scope to.
public struct PaletteHost: Hashable, Sendable {
    public let ref: HostRef
    public let name: String

    public init(ref: HostRef, name: String) {
        self.ref = ref
        self.name = name
    }
}

/// What the palette was opened over: the window's host, session and agent, the hosts it can scope to, and the scope.
public struct PaletteContext: Sendable {
    public let windowHost: HostRef
    /// The connected hosts, the window's among them; their order is the host scope's cycle order.
    public let hosts: [PaletteHost]
    public let session: SessionID?
    public let agent: AgentID?
    /// The project of the window's session, or the one whose page it shows (#1581).
    public let project: ProjectID?
    public internal(set) var hostScope: PaletteHostScope
    /// The scope shown (`PaletteScope.id`), the one an async search runs in; nil at the root.
    public internal(set) var scope: String?
    /// Where an Open… row puts its tab (#1428); ⇥ cycles it inside a `cyclesDestination` scope.
    public internal(set) var destination: PaletteDestination

    public init(
        windowHost: HostRef, hosts: [PaletteHost], session: SessionID? = nil, agent: AgentID? = nil, project: ProjectID? = nil,
        destination: PaletteDestination = .auto
    ) {
        self.windowHost = windowHost
        self.hosts = hosts
        self.session = session
        self.agent = agent
        self.project = project
        self.hostScope = .host(windowHost)
        self.destination = destination
    }

    func searching(in scope: String?) -> PaletteContext {
        var context = self
        context.scope = scope
        return context
    }

    /// The hosts async sections ask: the scoped one, or every host for All hosts.
    public var targetHosts: [HostRef] {
        switch hostScope {
        case .host(let ref): [ref]
        case .all: hosts.map(\.ref)
        }
    }
}

/// A row's matched line, shown in place of its title with `matches` (UTF-16 ranges) emphasised.
public struct PaletteSnippet: Hashable, Sendable {
    public let text: String
    public let matches: [HistorySearchMatch]

    public init(text: String, matches: [HistorySearchMatch]) {
        self.text = text
        self.matches = matches
    }

    /// `text` cut into runs, each matched or not. A range that is out of bounds, overlaps an earlier one or splits a
    /// surrogate pair is skipped.
    public var runs: [(text: String, isMatch: Bool)] {
        let units = text.utf16
        var result: [(text: String, isMatch: Bool)] = []
        var done = text.startIndex
        for match in matches where match.start >= 0 && match.length > 0 && match.start < units.count
            && match.length <= units.count - match.start {
            let from = units.index(units.startIndex, offsetBy: match.start)
            let to = units.index(from, offsetBy: match.length)
            // nil: the offset falls inside a surrogate pair.
            guard let start = from.samePosition(in: text.unicodeScalars), let end = to.samePosition(in: text.unicodeScalars),
                  start >= done else { continue }
            if start > done { result.append((String(text[done ..< start]), false)) }
            result.append((String(text[start ..< end]), true))
            done = end
        }
        if done < text.endIndex { result.append((String(text[done...]), false)) }
        return result
    }
}

/// One row: a title matched by the palette (plus `keywords`), in a section, with its actions (the first = ↵, the
/// second = ⌘↵, all of them in the ⌘K list). Ids are unique across plugins and hosts (a duplicate shows once).
public struct PaletteItem: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String?
    public let symbol: String?
    public let section: String
    public let keywords: [String]
    /// The host a fanned-out row came from (labelled when the palette spans hosts).
    public let host: HostRef?
    /// The key chord that runs the row's command outside the palette (`CommandShortcut.displayText`), at the row's end.
    public let shortcut: String?
    public let actions: [PaletteAction]
    public let snippet: PaletteSnippet?
    /// A provider's mark leading the row in the ⌘K list's steps.
    public let providerIcon: ProviderIcon?
    /// A project's own mark leading the row, instead of `symbol`.
    public let projectMark: PaletteProjectMark?
    /// The current pick of its list: a checkmark at the row's end, never a symbol (#1327).
    public let isChecked: Bool
    /// Choosing the row counts for `PaletteRecents`; false for one-off results.
    public let recordsUse: Bool

    public init(
        id: String, title: String, subtitle: String? = nil, symbol: String? = nil, section: String, keywords: [String] = [],
        host: HostRef? = nil, shortcut: String? = nil, actions: [PaletteAction], snippet: PaletteSnippet? = nil,
        recordsUse: Bool = true, providerIcon: ProviderIcon? = nil, isChecked: Bool = false, projectMark: PaletteProjectMark? = nil
    ) {
        self.projectMark = projectMark
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.section = section
        self.keywords = keywords
        self.host = host
        self.shortcut = shortcut
        self.actions = actions
        self.snippet = snippet
        self.recordsUse = recordsUse
        self.providerIcon = providerIcon
        self.isChecked = isChecked
    }
}

/// What an action does: run (then the palette closes), push a view, narrow to a scope, scope the hosts asked (the query
/// clears, the palette stays), or apply a pick on a pushed step and go back to the page that pushed it.
public enum PaletteEffect: Sendable {
    case run(@MainActor @Sendable () -> Void)
    case apply(@MainActor @Sendable () -> Void)
    /// Push the page `make` builds when chosen (built then, not with every row: New Session's draft, #866); nil = nothing
    /// to show, the palette closes as after a run.
    case pushPage(@MainActor @Sendable () -> PalettePage?)
    case push(PalettePage)
    case enterScope(String)
    case setHostScope(PaletteHostScope)
}

public struct PaletteAction: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String?
    public let effect: PaletteEffect
    /// A step's row (a list page shown in the ⌘K list): its second line, provider mark and current-pick check.
    public let subtitle: String?
    public let providerIcon: ProviderIcon?
    public let projectMark: PaletteProjectMark?
    public let isChecked: Bool
    /// The region the tab this action opens lands in (Open…'s rows): the window previews it. Nil = opens no tab, or unknown.
    /// Read each time it is shown, never kept: the layout can change while the palette is up.
    public let landing: (@MainActor @Sendable () -> LayoutRegion?)?
    /// What the list's field matches besides the title.
    var searchKeywords: [String] { subtitle.map { [$0] } ?? [] }

    public init(
        id: String, title: String, symbol: String? = nil, effect: PaletteEffect, subtitle: String? = nil,
        providerIcon: ProviderIcon? = nil, isChecked: Bool = false, projectMark: PaletteProjectMark? = nil,
        landing: (@MainActor @Sendable () -> LayoutRegion?)? = nil
    ) {
        self.landing = landing
        self.projectMark = projectMark
        self.subtitle = subtitle
        self.providerIcon = providerIcon
        self.isChecked = isChecked
        self.id = id
        self.title = title
        self.symbol = symbol
        self.effect = effect
    }

    /// An action that runs `perform`, then closes the palette.
    public init(id: String, title: String, symbol: String? = nil, perform: @escaping @MainActor @Sendable () -> Void) {
        self.init(id: id, title: title, symbol: symbol, effect: .run(perform))
    }
}

/// A pushed view, described as data (each platform renders it): its breadcrumb title and content.
public struct PalettePage: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let content: PaletteContent

    public init(id: String, title: String, content: PaletteContent) {
        self.id = id
        self.title = title
        self.content = content
    }
}

public enum PaletteContent: Sendable {
    /// Rows the field filters, like the root's.
    case list([PaletteItem])
    case form(PaletteForm)
    /// New Session (#866): the composer, its header steps and status bar, drawn by each platform from the draft.
    case newSession(NewSessionDraft)
    /// Add Project (#916): the host's folder browser, drawn by each platform from the draft.
    case addProject(AddProjectDraft)
    /// Where a cloned or new project goes (#1725), pushed over its form.
    case location(LocationPickerModel)
}

/// What a form's values say right now: the inline problem under each field (by field id) and whether they can be submitted.
public struct PaletteFormValidation: Equatable, Sendable {
    public var problems: [String: String]
    public var canSubmit: Bool

    public init(problems: [String: String] = [:], canSubmit: Bool = true) {
        self.problems = problems
        self.canSubmit = canSubmit
    }

    public static let valid = PaletteFormValidation()
}

/// What a form holds: the typed values by field id, and the placeholders `PaletteForm.suggest` last filled in (cleared
/// by every edit, so a stale one is never read). `values[id]` reads a value; a literal is a dictionary of values.
public struct PaletteFormValues: Equatable, Sendable, ExpressibleByDictionaryLiteral {
    public var values: [String: String]
    public var placeholders: [String: String]

    public init(values: [String: String] = [:], placeholders: [String: String] = [:]) {
        self.values = values
        self.placeholders = placeholders
    }

    public init(dictionaryLiteral elements: (String, String)...) {
        self.init(values: Dictionary(elements) { _, last in last })
    }

    public subscript(id: String) -> String? { values[id] }
}

/// A form page: its fields, `validate` (re-run on every edit: inline problems, and whether ↵ submits) and `submit` (the
/// values by field id) returning an error to show, or nil to close. `suggest` (optional) asks for placeholders after
/// each edit settles (debounced, cancelled by the next edit): by field id, shown as that field's prompt.
public struct PaletteForm: Sendable {
    public let fields: [PaletteFormField]
    public let submitTitle: String
    public let validate: @MainActor @Sendable (PaletteFormValues) -> PaletteFormValidation
    public let submit: @MainActor @Sendable (PaletteFormValues) async -> String?
    public let suggest: (@MainActor @Sendable ([String: String]) async -> [String: String])?

    public init(
        fields: [PaletteFormField], submitTitle: String,
        validate: @escaping @MainActor @Sendable (PaletteFormValues) -> PaletteFormValidation = { _ in .valid },
        suggest: (@MainActor @Sendable ([String: String]) async -> [String: String])? = nil,
        submit: @escaping @MainActor @Sendable (PaletteFormValues) async -> String?
    ) {
        self.fields = fields
        self.submitTitle = submitTitle
        self.validate = validate
        self.suggest = suggest
        self.submit = submit
    }

    /// The fields shown for `values` (a field with `shownWhen` follows another field's value).
    public func visibleFields(for values: [String: String]) -> [PaletteFormField] {
        fields.filter { $0.isShown(for: values) }
    }
}

public struct PaletteFormField: Identifiable, Hashable, Sendable {
    public struct Option: Identifiable, Hashable, Sendable {
        public let id: String
        public let title: String

        public init(id: String, title: String) {
            self.id = id
            self.title = title
        }
    }

    public enum Kind: Hashable, Sendable {
        case text
        /// One of `options` (the value is the option's id); drawn as segments, never takes keyboard focus.
        case choice([Option])
        /// Several lines of text (↵ still submits; ⌥↵ adds a line).
        case textarea
        /// One of `options`, however many: a menu.
        case menu([Option])
        /// `"true"` or `"false"`, drawn as a switch.
        case toggle
    }

    /// Shown only while field `id` holds `value`.
    public struct Condition: Hashable, Sendable {
        public let id: String
        public let value: String

        public init(id: String, equals value: String) {
            self.id = id
            self.value = value
        }
    }

    public let id: String
    public let label: String
    public let placeholder: String
    public let initial: String
    public let kind: Kind
    public let shownWhen: Condition?
    /// A footnote under the field.
    public let help: String?
    /// Kept as typed: no keyboard capitals or corrections (iOS).
    public let isExact: Bool

    public init(
        id: String, label: String, placeholder: String = "", initial: String = "", kind: Kind = .text, shownWhen: Condition? = nil,
        help: String? = nil, isExact: Bool = false
    ) {
        self.id = id
        self.label = label
        self.placeholder = placeholder
        self.initial = initial
        self.kind = kind
        self.shownWhen = shownWhen
        self.help = help
        self.isExact = isExact
    }

    public var takesFocus: Bool { kind == .text || kind == .textarea }

    public func isShown(for values: [String: String]) -> Bool {
        guard let shownWhen else { return true }
        return values[shownWhen.id] == shownWhen.value
    }
}

/// A built-in feature's contribution to the palette. Instant items are matched by the palette; async items are what a
/// daemon found for the query (asked per host in the host scope, debounced, cancelled per keystroke), shown as given.
@MainActor public protocol PalettePlugin: AnyObject, Sendable {
    var id: String { get }
    var sections: [PaletteSection] { get }
    var scopes: [PaletteScope] { get }
    /// The candidates the palette matches against the query.
    func items(in context: PaletteContext) -> [PaletteItem]
    /// What shows before anything is typed at the root.
    func emptyStateItems(in context: PaletteContext) -> [PaletteItem]
    /// The rows a recent pick may bring back into the empty state's Recent section (default: `items`).
    func recentItems(in context: PaletteContext) -> [PaletteItem]
    /// `query`'s results on `host`, for the plugin's async sections.
    func asyncItems(matching query: String, on host: HostRef, in context: PaletteContext) async -> [PaletteItem]
    /// Rows a query in this plugin's own syntax asks for (`:120` = go to line, #1171): at the root, the first plugin
    /// answering non-nil has its rows shown alone, unmatched, and no daemon is asked. Nil = not this plugin's syntax.
    func directItems(for query: String, in context: PaletteContext) -> [PaletteItem]?
    /// Loads what the plugin's instant items need from a daemon, once per palette (Open…'s panels, #1428); true = its
    /// items changed (the palette rebuilds, keeping the selection).
    func prepare(in context: PaletteContext) async -> Bool
}

public extension PalettePlugin {
    func prepare(in context: PaletteContext) async -> Bool { false }
    var scopes: [PaletteScope] { [] }
    func items(in context: PaletteContext) -> [PaletteItem] { [] }
    func emptyStateItems(in context: PaletteContext) -> [PaletteItem] { [] }
    func recentItems(in context: PaletteContext) -> [PaletteItem] { items(in: context) }
    func asyncItems(matching query: String, on host: HostRef, in context: PaletteContext) async -> [PaletteItem] { [] }
    func directItems(for query: String, in context: PaletteContext) -> [PaletteItem]? { nil }
}
