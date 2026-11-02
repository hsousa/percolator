import Foundation
import PercolatorProtocol

/// A tab's title and symbol, derived from the surface and its session. Pure, so naming is tested.
public struct TabPresentation: Equatable, Sendable {
    public let title: String
    public let symbol: String
    public let isExited: Bool

    public init(surface: Surface, session: Session) {
        switch surface {
        case .home:
            title = String(localized: "Home", bundle: #bundle)
            symbol = "house"
            isExited = false
        case .agent:
            title = String(localized: "Agent", bundle: #bundle)
            symbol = "sparkles"
            isExited = false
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
        case .settings:
            title = String(localized: "Settings", bundle: #bundle)
            symbol = "gearshape"
            isExited = false
        case .tasks:
            title = String(localized: "Tasks", bundle: #bundle)
            symbol = "list.bullet.rectangle"
            isExited = false
        case .unknown(let kind, _, _):
            title = kind
            symbol = "questionmark.square.dashed"
            isExited = false
        }
    }
}
