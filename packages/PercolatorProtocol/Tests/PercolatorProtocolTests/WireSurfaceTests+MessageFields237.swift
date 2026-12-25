import Foundation

/// Version 237's message field pins (#1605): 236's plus the project folder beside the target branch.
extension WireSurfaceTests {
    static let messageFieldSurfaces237: [String: [String]] = messageFieldSurfaces236.merging([
        "ProjectMergeQueue": ["consent", "entries", "folder", "pause", "projectID", "recent", "request", "shared"],
        "ProjectFolderStatus": ["behind", "detail", "hookFailure", "reason"],
        "MergeQueueCommands": ["landed", "updatesProjectFolder", "verify"],
        "MergeQueueUpdateFolderParams": ["force", "projectID"],
    ]) { $1 }
}
