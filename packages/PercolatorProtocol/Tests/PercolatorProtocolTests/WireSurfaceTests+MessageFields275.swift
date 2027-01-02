import Foundation
@testable import PercolatorProtocol

/// Version 275's message field pins (#1726): 274's plus cloning into a project.
extension WireSurfaceTests {
    static let messageFieldSurfaces275: [String: [String]] = messageFieldSurfaces274.merging([
        "DaemonDrain": ["action", "blockerCount", "blockers", "clones", "holdsNewWork"],
        "ProjectClone": ["failure", "id", "path", "percent", "phase", "projectID", "space", "url"],
        "ProjectCloneFailure": ["kind", "leftFiles", "message"],
        "ProjectCloneParams": ["name", "parent", "space", "url"],
        "ProjectCloneTarget": ["id"],
        "ProjectClones": ["clones"],
    ]) { $1 }

    /// The keys of 275's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields275() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let space = SpaceID(host: browserTab.host, local: "s"), failure = ProjectCloneFailure(kind: .signIn, message: "m", leftFiles: true)
        let clone = ProjectClone(
            id: "c", url: "u", path: "/p", space: space, phase: .failed, percent: 1, projectID: ProjectID(host: browserTab.host, local: "p"),
            failure: failure)
        return try [
            "DaemonDrain": keys(DaemonDrain(action: .restart, blockers: [], holdsNewWork: false, clones: 1)),
            "ProjectClone": keys(clone),
            "ProjectCloneFailure": keys(failure),
            "ProjectCloneParams": keys(ProjectCloneParams(url: "u", parent: "/", name: "n", space: space)),
            "ProjectCloneTarget": keys(ProjectCloneTarget(id: "c")),
            "ProjectClones": keys(ProjectClones(clones: [clone])),
        ]
    }
}
