import Foundation
import PercolatorProtocol

/// A tab the person closed, with what opening it again needs (#1535): its record is gone from the session by then.
public struct ClosedTab: Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// Tasks, Diff, Files, Settings: the same tab opens again; an agent's: the agent itself does (`agent.reopen`).
        case surface(Surface)
        /// The last page; "" is a new tab (nothing loaded, or a page `browser.open` refuses).
        case browser(url: String)
        case preview(path: String)
        case simulator(udid: String?)
        case panel(name: String, props: [String: JSONValue]?, state: [String: JSONValue]?, tables: [String: PanelTableColumns]? = nil)
        /// The process is gone: a new terminal from the same preset (nil: a plain shell).
        case terminal(preset: String?)
    }

    public let content: Content
    public let region: LayoutRegion
    public let index: Int

    public init(content: Content, region: LayoutRegion, index: Int) {
        self.content = content
        self.region = region
        self.index = index
    }

    /// Nil when `surface` isn't open in `session`, or is of a kind this app can't open again.
    public init?(closing surface: Surface, in session: Session) {
        let layout = session.effectiveLayout
        guard let region = layout.region(of: surface), let index = layout.surfaces(in: region).firstIndex(of: surface) else { return nil }
        let content: Content? = switch surface {
        case .agent, .tasks, .diff, .files, .settings: .surface(surface)
        case .browser(let id): session.browserTabs?.first { $0.id == id }.map { .browser(url: Self.reopenable($0.url)) }
        case .preview(let id): session.previewTabs?.first { $0.id == id }.map { .preview(path: $0.path) }
        case .simulator(let id): session.simulatorTabs?.first { $0.id == id }.map { .simulator(udid: $0.udid) }
        case .panel(let id): session.panelTabs?.first { $0.id == id }.map { .panel(name: $0.panel, props: $0.props, state: $0.state, tables: $0.tables) }
        case .terminal(let id): session.terminals.first { $0.id == id }.map { .terminal(preset: $0.preset) }
        case .unknown: nil
        }
        guard let content else { return nil }
        self.init(content: content, region: region, index: index)
    }

    /// `url` when `browser.open` takes it (http, https, file), else "".
    private static func reopenable(_ url: String) -> String {
        guard let scheme = URL(string: url)?.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return "" }
        return url
    }

    /// Whether opening it would bring something back: its agent is still held (closed; open for its Tasks) and no open tab
    /// shows the same thing.
    /// `closing`: tabs the daemon closed that `session` may still list.
    public func canReopen(in session: Session, closing: Set<Surface> = []) -> Bool {
        switch content {
        case .surface(let surface):
            if case .agent(let id) = surface {
                return closing.contains(surface) || session.closedAgents?.contains { $0.id == id } == true
            }
            if case .tasks(let id) = surface, !session.agents.contains(where: { $0.id == id }) { return false }
            return closing.contains(surface) || session.effectiveLayout.region(of: surface) == nil
        // The daemon answers these with the open tab showing the same thing: nothing would come back.
        case .browser(let url): return url.isEmpty || session.browserTabs?.contains { $0.url == url && !closing.contains(.browser($0.id)) } != true
        case .preview(let path): return session.previewTabs?.contains { $0.path == path && !closing.contains(.preview($0.id)) } != true
        case .simulator(let udid): return udid == nil || session.simulatorTabs?.contains { $0.udid == udid && !closing.contains(.simulator($0.id)) } != true
        case .panel(let name, let props, _, _):
            return session.panelTabs?.contains {
                $0.panel == name && ($0.props ?? [:]) == (props ?? [:]) && !closing.contains(.panel($0.id))
            } != true
        case .terminal: return true
        }
    }
}

/// The tabs closed in one window, newest last, per session (#1535). In memory only.
public struct ClosedTabs: Equatable, Sendable {
    /// The most kept per session; the oldest go first.
    public static let limit = 20

    private var tabs: [SessionID: [ClosedTab]] = [:]

    public init() {}

    public mutating func add(_ tab: ClosedTab, in session: SessionID) {
        tabs[session] = Array(((tabs[session] ?? []) + [tab]).suffix(Self.limit))
    }

    public func canReopen(in session: Session, closing: Set<Surface> = []) -> Bool {
        session.status != .archived && tabs[session.id]?.contains { $0.canReopen(in: session, closing: closing) } == true
    }

    /// Removes and returns the newest tab that can open again; those above it that can't are dropped.
    public mutating func takeLast(in session: Session, closing: Set<Surface> = []) -> ClosedTab? {
        guard session.status != .archived else { return nil }
        var left = tabs[session.id] ?? []
        defer { tabs[session.id] = left.isEmpty ? nil : left }
        while let tab = left.popLast() {
            if tab.canReopen(in: session, closing: closing) { return tab }
        }
        return nil
    }

    /// Drops the sessions gone or archived.
    public mutating func prune(keeping sessions: [Session]) {
        guard !tabs.isEmpty else { return }
        let live = Set(sessions.filter { $0.status != .archived }.map(\.id))
        tabs = tabs.filter { live.contains($0.key) }
    }
}
