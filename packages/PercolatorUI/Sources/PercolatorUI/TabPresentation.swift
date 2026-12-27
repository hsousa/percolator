import Foundation
import PercolatorClient
import PercolatorProtocol

/// A tab's title and symbol, derived from the surface and its session. Pure, so naming is tested.
public struct TabPresentation: Equatable, Sendable {
    public let title: String
    public let symbol: String
    public let isExited: Bool
    /// A browser tab's favicon (#398, PNG); the strip shows it in place of `symbol` when it decodes. Nil elsewhere.
    public private(set) var favicon: Data?
    /// A panel tab's badge (#1419, the tree's root badge): drawn after the title, count style. Nil elsewhere.
    public private(set) var badge: PanelBadge?
    /// A running terminal's program icon (#1393), in place of `symbol`; nil: a shell at its prompt, a program without an
    /// icon, an exited terminal, an older daemon.
    public private(set) var programIcon: ProgramIcon?
    /// An agent tab's icon (#1454): its provider's mark, in place of `symbol`; nil elsewhere and until the host's
    /// providers are known.
    public private(set) var providerIcon: ProviderIcon?
    /// An agent tab's state (#1454), its own and never a neighbour's: a `StatusGlyph` after the title, beside the mark (#1621). Nil at rest.
    public private(set) var state: SidebarModel.GlyphState?
    /// `state` in words, for the tooltip and VoiceOver.
    public var stateText: String? { state.map { String(localized: StatusGlyphStyle(state: $0).label) } }
    /// `title` and the program running in a terminal, for the tooltip and VoiceOver ("Terminal, running nvim"); nil
    /// where the title says it all.
    public private(set) var programTitle: String?

    /// A browser tab's title: the page's, else the URL's host:port (a local file page's file name), else "New Tab"
    /// (nothing loaded yet).
    public static func browserTitle(_ tab: BrowserTab?) -> String {
        if let title = tab?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty { return title }
        if let url = tab?.url, let place = BrowserURL.hostAndPort(url) ?? localFileName(url) { return place }
        return String(localized: "New Tab", bundle: #bundle)
    }

    /// A browser tab's second line under its page title (#1262 title menu): the page's host (`BrowserCapsule.title`);
    /// nil while the title already is the host (no page title, or one that says the same) or nothing is loaded.
    public static func browserSubtitle(_ tab: BrowserTab?) -> String? {
        guard let title = tab?.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let host = BrowserCapsule.title(url: tab?.url), host != title else { return nil }
        return host
    }

    /// The file name a `file://` address names (ADR 0022), decoded; nil for anything else or a bare folder.
    static func localFileName(_ url: String) -> String? {
        guard url.prefix(7).lowercased() == "file://", let parsed = URL(string: url) else { return nil }
        let name = parsed.lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    /// Its own name (`Session.name(of:)`), else its provider's (`Agent` until they are reported).
    private static func agentTitle(_ id: AgentID, in session: Session, provider: ProviderInfo?) -> String {
        session.name(of: id) ?? provider.map { ProviderDisplay.name(for: $0) } ?? String(localized: "Agent", bundle: #bundle)
    }

    /// `providers`: the host's, for an agent's name and mark.
    public init(surface: Surface, session: Session, providers: [ProviderInfo] = [], now: Date = Date()) {
        switch surface {
        case .agent(let id):
            let agent = session.agents.first { $0.id == id }
            let provider = agent.flatMap { agent in providers.first { $0.id == agent.resolvedProvider } }
            title = Self.agentTitle(id, in: session, provider: provider)
            symbol = "sparkles"
            isExited = false
            providerIcon = provider.map { ProviderIcon.icon(for: $0) }
            let glyph = agent.map { SidebarModel.glyph(of: $0, now: now) }
            state = glyph == .idle ? nil : glyph
        case .diff:
            title = String(localized: "Diff", bundle: #bundle)
            symbol = "plusminus"
            isExited = false
        case .files:
            title = String(localized: "Files", bundle: #bundle)
            symbol = "folder"
            isExited = false
        case .terminal(let id):
            let info = session.terminals.first { $0.id == id }
            title = info?.name ?? String(localized: "Terminal", bundle: #bundle)
            symbol = "apple.terminal"
            isExited = info?.state == .exited
            if let info, info.state == .running, let program = info.program?.first {
                programIcon = ProgramIcon.resolve(info.program)
                programTitle = String(localized: "\(info.name), running \(program)", bundle: #bundle)
            }
        case .settings:
            title = String(localized: "Settings", bundle: #bundle)
            symbol = "gearshape"
            isExited = false
        case .tasks(let id):
            // Named beside other agents, whose Tasks tabs would read the same.
            title = session.agents.count > 1
                ? session.name(of: id).map { String(localized: "Tasks: \($0)", bundle: #bundle) } ?? String(localized: "Tasks", bundle: #bundle)
                : String(localized: "Tasks", bundle: #bundle)
            symbol = "list.bullet.rectangle"
            isExited = false
        case .browser(let id):
            let tab = session.browserTabs?.first { $0.id == id }
            title = Self.browserTitle(tab)
            symbol = "globe"
            isExited = false
            favicon = tab?.favicon
        case .simulator:
            title = String(localized: "Simulator", bundle: #bundle)
            symbol = "iphone"
            isExited = false
        case .preview(let id):
            // #475: the file's name (its stored path's last component); #476: its type's icon.
            let path = session.previewTabs?.first { $0.id == id }?.path ?? ""
            let name = path.split(separator: "/").last.map(String.init) ?? ""
            title = name.isEmpty ? String(localized: "Preview", bundle: #bundle) : name
            symbol = FilePreviewPresentation.symbol(forPath: path)
            isExited = false
        case .panel(let id):
            // #1419: the manifest's title and symbol once a run read them, else the panel's name.
            let tab = session.panelTabs?.first { $0.id == id }
            let name = tab?.title ?? tab?.panel ?? ""
            title = name.isEmpty ? String(localized: "Panel", bundle: #bundle) : name
            symbol = tab?.symbol ?? "rectangle.stack"
            isExited = false
            badge = tab?.badge
        case .unknown where surface == .overview:
            title = String(localized: "Overview", bundle: #bundle)
            symbol = "square.grid.2x2"
            isExited = false
        case .unknown(let kind, _, _):
            title = kind
            symbol = "questionmark.square.dashed"
            isExited = false
        }
    }
}
