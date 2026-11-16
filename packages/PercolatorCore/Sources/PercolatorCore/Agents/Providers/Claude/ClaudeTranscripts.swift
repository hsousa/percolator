import Foundation
import OSLog
import PercolatorProtocol

/// Where Claude Code keeps conversation transcripts: `<config>/projects/<folder>/<session-id>.jsonl`.
enum ClaudeTranscripts {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    /// `$CLAUDE_CONFIG_DIR`, else `~/.claude`, using the agent's environment.
    static func configDirectory(environment: [String: String]) -> URL {
        if let directory = environment["CLAUDE_CONFIG_DIR"], !directory.isEmpty {
            return URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true)
        }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home, isDirectory: true).appending(path: ".claude", directoryHint: .isDirectory)
    }

    /// Claude's folder name for a working directory: its real path with every character other than
    /// ASCII letters and digits replaced by "-".
    static func folderName(forWorkspace workspace: URL) -> String {
        String(workspace.canonicalized.path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }

    /// The transcript for `sessionID`, looked up in the workspace's folder first, then, with `searchAllFolders`, in every
    /// project folder (Claude shortens very long folder names, and a session may have started elsewhere). That scan reads
    /// the whole `projects` directory, so callers that know the session has never run pass false.
    static func find(sessionID: String, workspace: URL, environment: [String: String], searchAllFolders: Bool = true) -> URL? {
        let projects = configDirectory(environment: environment).appending(path: "projects", directoryHint: .isDirectory)
        guard ClaudeLaunch.isValidSessionID(sessionID) else { return nil }
        let fileName = "\(sessionID).jsonl"
        let direct = projects.appending(path: folderName(forWorkspace: workspace)).appending(path: fileName)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: direct.path) { return direct }
        guard searchAllFolders else { return nil }
        let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appending(path: fileName) }.first { fileManager.fileExists(atPath: $0.path) }
    }

    /// Copies `sessionID`'s transcript (and its `<id>/` sidecar folder: subagents, tool results) from wherever `find` finds
    /// it into `workspace`'s project folder (#749: a session restored into another folder). A transcript already there is
    /// left alone; the source is kept. Best effort: a failure is logged and the next launch starts a new conversation.
    static func relocate(sessionID: String, to workspace: URL, environment: [String: String]) {
        guard let source = find(sessionID: sessionID, workspace: workspace, environment: environment) else { return }
        let folder = configDirectory(environment: environment).appending(path: "projects", directoryHint: .isDirectory)
            .appending(path: folderName(forWorkspace: workspace), directoryHint: .isDirectory)
        let target = folder.appending(path: source.lastPathComponent)
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: target.path) else { return }
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: target)
            let sidecar = source.deletingLastPathComponent().appending(path: sessionID, directoryHint: .isDirectory)
            let sidecarTarget = folder.appending(path: sessionID, directoryHint: .isDirectory)
            if fileManager.fileExists(atPath: sidecar.path), !fileManager.fileExists(atPath: sidecarTarget.path) {
                try fileManager.copyItem(at: sidecar, to: sidecarTarget)
            }
        } catch {
            logger.error("Couldn't copy transcript \(sessionID, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    /// Claude cuts a folder name longer than this and appends a hash.
    static let maxFolderNameLength = 200

    /// The workspace's own folder, else (only for a name Claude would have shortened) every folder starting with the first
    /// 200 characters of the name and a "-": that is where Claude puts a long path's transcripts. Unrelated folders are never listed.
    private static func transcriptFolders(in projects: URL, workspace: URL) -> [URL] {
        let name = folderName(forWorkspace: workspace)
        let exact = projects.appending(path: name, directoryHint: .isDirectory)
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: exact.path) || name.count <= maxFolderNameLength { return [exact] }
        let prefix = String(name.prefix(maxFolderNameLength)) + "-" // Claude appends "-<hash>"
        let folders = (try? fileManager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.filter { $0.lastPathComponent.hasPrefix(prefix) }
    }

    /// The ids of the transcripts in the workspace's folder that were created (not merely written) at or after `since` and
    /// aren't in `excluding`: what a `/clear` or a fork inside the TUI leaves behind, but also any `claude` run by hand there
    /// meanwhile. A transcript created earlier and written since (another conversation resumed) is never one.
    static func created(in workspace: URL, environment: [String: String], since: Date, excluding: Set<String>) -> [String] {
        let projects = configDirectory(environment: environment).appending(path: "projects", directoryHint: .isDirectory)
        let files = transcriptFolders(in: projects, workspace: workspace).flatMap {
            (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: [.creationDateKey])) ?? []
        }
        return files.compactMap { url -> String? in
            guard url.pathExtension == "jsonl" else { return nil }
            let id = url.deletingPathExtension().lastPathComponent
            guard ClaudeLaunch.isValidSessionID(id), !excluding.contains(id),
                  let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  date >= since else { return nil }
            return id
        }
    }
}
