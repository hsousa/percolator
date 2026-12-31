import Foundation
import PercolatorClient
import PercolatorProtocol

/// The inert source of a panel picture (#1427, ADR 0052): one fixed view of the asked tree, the asked toolbar state on a
/// stand-in tab, and nothing that reaches a daemon. Every act, state change, approval and refresh is refused, so a
/// picture never runs a verb or a callback whatever its tree carries.
@MainActor
final class PanelPictureSource: PanelTabSource {
    static let host = HostID(rawValue: "picture")
    static let key = PanelTabKey(session: SessionID(host: host, local: "picture"), tab: PanelTabID(host: host, local: "picture"))
    static let refusal = ProtocolError(code: .unsupported, message: "A panel picture runs nothing")

    private let view: PanelView
    private let stand: Session
    /// What reached a refusal (test seam): always empty unless something tried to act.
    private(set) var refused: [String] = []

    init(_ render: PanelRender) {
        var view = PanelView(sessionID: Self.key.session, tabID: Self.key.tab, tree: render.tree, updatedAt: Date(timeIntervalSince1970: 0))
        // No host is allowed: each remote image draws the box that asks.
        view.imageHosts = []
        self.view = view
        var session = Session(
            id: Self.key.session, projectID: ProjectID(host: Self.host, local: "picture"), name: "", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
        session.panelTabs = [PanelTab(id: Self.key.tab, panel: "picture", state: render.state)]
        stand = session
    }

    var linkGeneration: Int { 0 }
    func supports(method: String) -> Bool { false }
    var reloadsPanelDetails: Bool { false }
    func session(_ id: SessionID) -> Session? { id == stand.id ? stand : nil }
    var projects: [Project] { [] }
    func panelViews() -> AsyncStream<PanelView> { AsyncStream { $0.finish() } }
    func panelView(session: SessionID, tab: PanelTabID) async throws -> PanelView { view }

    func setPanelState(session: SessionID, tab: PanelTabID, state: [String: JSONValue]) async throws {
        refused.append("state")
        throw Self.refusal
    }

    func setPanelColumns(session: SessionID, tab: PanelTabID, table: String, columns: PanelTableColumns?) async throws {
        refused.append("columns")
        throw Self.refusal
    }

    func actInPanel(session: SessionID, tab: PanelTabID, input: PanelUserInput, key: String?) async throws -> PanelActed {
        refused.append("act")
        throw Self.refusal
    }

    func trustPanel(session: SessionID, panel: String, hash: String) async throws {
        refused.append("trust")
        throw Self.refusal
    }

    func refreshPanel(session: SessionID, tab: PanelTabID) async throws {
        refused.append("refresh")
        throw Self.refusal
    }

    func panelImage(session: SessionID, tab: PanelTabID, url: String) async throws -> PanelImage {
        refused.append("image")
        throw Self.refusal
    }

    func setPanelImageHost(session: SessionID, tab: PanelTabID, host: String, allowed: Bool) async throws {
        refused.append("imageHost")
        throw Self.refusal
    }
}
