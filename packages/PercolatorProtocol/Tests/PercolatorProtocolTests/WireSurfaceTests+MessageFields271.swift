import Foundation
@testable import PercolatorProtocol

/// Version 271's message field pins (#544): 270's plus what to warn about before a folder becomes a project.
extension WireSurfaceTests {
    static let messageFieldSurfaces271: [String: [String]] = messageFieldSurfaces270.merging([
        "HostDestination": ["createsParent", "home", "parent", "path", "risk", "state"],
        "HostDirectory": ["entries", "home", "parent", "path", "places", "projectFolders", "projectID", "repository", "risk"],
        "HostEntry": ["hasConfig", "isRepo", "name", "projectID", "risk", "unreadable"],
        "HostRepository": ["path", "projectID", "risk"],
    ]) { $1 }

    /// The keys of 271's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields271() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let project = ProjectID(host: browserTab.host, local: "p")
        let repository = HostRepository(path: "/h", projectID: project, risk: .home)
        return try [
            "HostDestination": keys(HostDestination(path: "/a/b", parent: "/a", home: "/h", state: .newFolder, risk: .iCloud)),
            "HostDirectory": keys(HostDirectory(
                path: "/h", home: "/h", parent: "/", projectID: project, repository: repository, entries: [], places: [], projectFolders: [],
                risk: .home)),
            "HostEntry": keys(HostEntry(name: "h", projectID: project, risk: .home)),
            "HostRepository": keys(repository),
        ]
    }
}
