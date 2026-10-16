import Foundation
import PercolatorProtocol
@testable import PercolatorCore

struct ManagerFixture {
    let temp: TempDir
    let paths: PercolatorPaths
    let store: StateStore
    let hub: EventHub
    let manager: SessionManager
    let repo: URL

    static let host = HostID(rawValue: "test")

    static func make() async throws -> ManagerFixture {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let hub = EventHub()
        let store = StateStore(paths: paths, hub: hub)
        let manager = SessionManager(
            store: store, worktrees: WorktreeService(), configLoader: ConfigLoader(paths: paths),
            paths: paths, hostID: host, now: { Date(timeIntervalSince1970: 1_792_000_000) }
        )
        let repo = try await GitFixture.makeRepository(in: temp.url, name: "snout")
        return ManagerFixture(temp: temp, paths: paths, store: store, hub: hub, manager: manager, repo: repo)
    }
}
