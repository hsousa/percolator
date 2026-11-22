import Foundation
import PercolatorClient

/// The palette's Hosts section (#865): each connected host, ↵ scopes the palette to it (the query clears, the palette
/// stays), ⌘↵ opens its settings; with more than one host, All Hosts too. Listed whatever the host scope (it is the scope).
@MainActor public final class HostsPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "hosts", title: paletteText("Hosts"), order: 50)

    public let id = "hosts"
    public let sections = [HostsPalettePlugin.section]
    private let actions: any PaletteActions

    public init(actions: any PaletteActions) {
        self.actions = actions
    }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        let actions = actions
        let hosts = context.hosts.map { host in
            PaletteItem(
                id: "host:\(host.ref.rawValue)", title: host.name.isEmpty ? host.ref.rawValue : host.name,
                subtitle: context.hostScope == .host(host.ref) ? paletteText("Searching this host") : nil, symbol: "server.rack",
                section: Self.section.id, keywords: ["host", "mac", "scope"], actions: [
                    PaletteAction(id: "scope", title: paletteText("Search This Host"), effect: .setHostScope(.host(host.ref))),
                    PaletteAction(id: "settings", title: paletteText("Host Settings")) { actions.openHostSettings(host.ref) },
                ])
        }
        guard context.hosts.count > 1 else { return hosts }
        let all = PaletteItem(
            id: "host:all", title: paletteText("All Hosts"), subtitle: context.hostScope == .all ? paletteText("Searching all hosts") : nil,
            symbol: "square.stack.3d.up", section: Self.section.id, keywords: ["host", "scope", "everywhere"], actions: [
                PaletteAction(id: "scope", title: paletteText("Search All Hosts"), effect: .setHostScope(.all)),
            ])
        return hosts + [all]
    }
}
