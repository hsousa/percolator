import PercolatorClient
import PercolatorProtocol

/// The palette steps of a remote link (#1411) both apps open: the project picker when several projects hold the remote
/// (every time; nothing remembered) and the host choice before Add Project when none does and several hosts could add
/// it. Data only; the apps act through the closures.
public enum RemoteRoutePages {
    static let section = "remote"

    /// Row ids: host-qualified (a `HostID` isn't unique across Macs).
    public static func matchID(_ match: RemoteMatch) -> String { "remote-match:\(match.host.rawValue):\(match.project.id)" }
    public static func hostID(_ host: HostRef) -> String { "remote-host:\(host.rawValue)" }

    /// "Open owner/repo in…": one row per match (project name; its path and host below), in `GitRemoteRoute`'s order.
    @MainActor public static func picker(
        _ key: RemoteKey, matches: [RemoteMatch], hostName: (HostRef) -> String,
        open: @escaping @MainActor @Sendable (RemoteMatch) -> Void
    ) -> PalettePage {
        let items = matches.map { match in
            PaletteItem(
                id: matchID(match), title: match.project.name,
                subtitle: "\(ProjectsPalettePlugin.shortPath(match.project.path)) · \(hostName(match.host))", symbol: "folder",
                section: section, host: match.host,
                actions: [PaletteAction(id: "open", title: paletteText("Open"), symbol: "folder") { open(match) }],
                recordsUse: false, projectMark: PaletteProjectMark(match.project, host: match.host))
        }
        return PalettePage(id: "remote-picker", title: paletteText("Open \(key.path) in…"), content: .list(items))
    }

    /// "Add owner/repo on…": one row per host, This Mac first; choosing one pushes `add`'s Add Project step.
    @MainActor public static func hostChoice(
        _ key: RemoteKey, hosts: [HostRef], hostName: (HostRef) -> String, add: @escaping @MainActor @Sendable (HostRef) -> PalettePage?
    ) -> PalettePage {
        let items = hosts.map { host in
            PaletteItem(
                id: hostID(host), title: hostName(host), symbol: host == .local ? "laptopcomputer" : "desktopcomputer",
                section: section, host: host,
                actions: [PaletteAction(id: "add-project", title: paletteText("Add Project…"), symbol: "folder.badge.plus", effect: .pushPage {
                    add(host)
                })],
                recordsUse: false)
        }
        return PalettePage(id: "remote-hosts", title: paletteText("Add \(key.path) on…"), content: .list(items))
    }
}
