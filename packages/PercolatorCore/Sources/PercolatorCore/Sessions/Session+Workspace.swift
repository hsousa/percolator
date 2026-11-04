import Foundation
import PercolatorProtocol

extension Session {
    /// The folder this session works in: the project root for a `.root` session, the worktree path otherwise.
    func workspace(in project: Project) -> URL {
        switch workspace {
        case .root: URL(fileURLWithPath: project.path, isDirectory: true)
        case let .worktree(path, _, _, _): URL(fileURLWithPath: path, isDirectory: true)
        }
    }
}
