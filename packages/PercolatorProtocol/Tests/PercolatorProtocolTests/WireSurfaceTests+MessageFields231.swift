import Foundation
@testable import PercolatorProtocol

/// Version 231's message field pins (#1579, ADR 0060): 230's plus the sidebar's spaces.
extension WireSurfaceTests {
    static let sidebarSpace = SpaceID(host: HostID(rawValue: "h"), local: "sp")

    static let messageFieldSurfaces231: [String: [String]] = messageFieldSurfaces230.merging([
        "ProjectAddParams": ["path", "space"],
        "SidebarGroup": ["id", "name", "projectIDs", "space"],
        "SidebarLayout": ["entries", "projectSort", "sessionOrder", "sessionSort", "spaces"],
        "SidebarLayoutProjectEntry": ["id", "kind", "space"],
        "SidebarSpace": ["color", "icon", "id", "name"],
        "SpaceColor": ["blue", "gray", "green", "pink", "purple", "teal"],
        "SpaceIcon": ["letter", "symbol"],
    ]) { $1 }

    /// The keys of 231's new and changed types, every new field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields231() throws -> [String: [String]] {
        func object(_ value: some Encodable) throws -> [String: Any] {
            try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any] ?? [:]
        }
        func keys(_ value: some Encodable) throws -> [String] { try object(value).keys.sorted() }
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let space = SidebarSpace(id: sidebarSpace, name: "Main")
        let layout = SidebarLayout(entries: [.project(project)], spaces: [space], projectSpaces: [project: space.id])
        let entry = try (object(layout)["entries"] as? [[String: Any]])?.first ?? [:]
        return try [
            "ProjectAddParams": keys(ProjectAddParams(path: "/", space: space.id)),
            "SidebarGroup": keys(SidebarGroup(id: GroupID(host: HostID(rawValue: "h"), local: "g"), name: "g", space: space.id)),
            "SidebarLayout": keys(layout), "SidebarLayoutProjectEntry": entry.keys.sorted(), "SidebarSpace": keys(space),
            "SpaceColor": SpaceColor.allCases.map(\.rawValue).sorted(),
            "SpaceIcon": (keys(SpaceIcon.letter) + keys(SpaceIcon.symbol("s"))).sorted(),
        ]
    }
}
