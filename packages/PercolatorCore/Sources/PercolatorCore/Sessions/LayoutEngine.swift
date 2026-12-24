import Foundation
import PercolatorProtocol

/// Validates a `LayoutOp` against the session and applies it. Pure: `StateStore` persists the result.
enum LayoutEngine {
    static func apply(_ op: LayoutOp, to layout: SessionLayout, in session: Session) throws -> SessionLayout {
        var result = layout
        switch op {
        case let .openTab(surface, region, index):
            try requireExists(surface, in: session)
            remove(surface, from: &result)
            insert(surface, into: region, at: index, of: &result)
        case let .closeTab(surface):
            guard session.canClose(surface) else {
                throw ProtocolError(code: .invalidRequest, message: "An agent's tab closes with its agent (agent.close)")
            }
            remove(surface, from: &result)
        case let .moveTab(surface, region, index):
            guard result.region(of: surface) != nil else {
                throw ProtocolError(code: .notFound, message: "Tab \(surface.id) is not open")
            }
            remove(surface, from: &result)
            insert(surface, into: region, at: index, of: &result)
        case let .setFraction(region, value):
            guard region != .main else { throw ProtocolError(code: .invalidRequest, message: "The main region has no size") }
            guard value.isFinite else { throw ProtocolError(code: .invalidRequest, message: "Fraction is not a number") }
            let clamped = min(max(value, SessionLayout.fractionRange.lowerBound), SessionLayout.fractionRange.upperBound)
            if region == .bottom { result.bottomFraction = clamped } else { result.sideFraction = clamped }
        case let .setCollapsed(region, collapsed):
            guard region != .main else { throw ProtocolError(code: .invalidRequest, message: "The main region cannot be collapsed") }
            if region == .bottom { result.bottomCollapsed = collapsed } else { result.sideCollapsed = collapsed }
        }
        return result
    }

    private static func requireExists(_ surface: Surface, in session: Session) throws {
        switch surface {
        case .agent(let id), .tasks(let id):
            guard session.agents.contains(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: "No such agent \(id) in this session")
            }
        case .terminal(let id):
            guard session.terminals.contains(where: { $0.id == id }) else {
                throw ProtocolError(code: .notFound, message: "No such terminal \(id) in this session")
            }
        case .browser(let id):
            guard session.browserTabs?.contains(where: { $0.id == id }) == true else {
                throw ProtocolError(code: .notFound, message: "No such browser tab \(id) in this session")
            }
        case .simulator(let id):
            guard session.simulatorTabs?.contains(where: { $0.id == id }) == true else {
                throw ProtocolError(code: .notFound, message: "No such simulator tab \(id) in this session")
            }
        case .preview(let id):
            guard session.previewTabs?.contains(where: { $0.id == id }) == true else {
                throw ProtocolError(code: .notFound, message: "No such file preview \(id) in this session")
            }
        case .panel(let id):
            guard session.panelTabs?.contains(where: { $0.id == id }) == true else {
                throw ProtocolError(code: .notFound, message: "No such panel \(id) in this session")
            }
        case .diff, .files, .settings:
            break
        case .unknown(let kind, _, _):
            throw ProtocolError(code: .invalidRequest, message: "Cannot open a \(kind) tab: unsupported by this daemon")
        }
    }

    private static func remove(_ surface: Surface, from layout: inout SessionLayout) {
        for region in LayoutRegion.allCases {
            layout.setSurfaces(layout.surfaces(in: region).filter { $0 != surface }, in: region)
        }
    }

    private static func insert(_ surface: Surface, into region: LayoutRegion, at index: Int?, of layout: inout SessionLayout) {
        var surfaces = layout.surfaces(in: region)
        let position = min(max(index ?? surfaces.count, 0), surfaces.count)
        surfaces.insert(surface, at: position)
        layout.setSurfaces(surfaces, in: region)
    }
}
