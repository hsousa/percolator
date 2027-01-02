import Foundation

/// The conversations in a Claude config directory (`projects/<folder>/<session-id>.jsonl`) with the folder each started in
/// (#1728). The folder's own name loses characters, so the folder is read from the transcript, and nothing else is.
enum ClaudeStoredConversations {
    /// The first line with a folder follows at most a few lines; a pasted picture can make those long.
    static let maxBytes = 4 << 20

    private struct Line: Decodable {
        var cwd: String
        /// A transcript's own key; what `--output-format stream-json` printed has `session_id`.
        var sessionId: String?
        var isSidechain: Bool?
    }

    static func read(in configDirectory: URL, mayRead: (URL) -> Bool) -> [StoredConversation] {
        let projects = configDirectory.appending(path: "projects", directoryHint: .isDirectory)
        guard mayRead(projects) else { return [] }
        return entries(projects).filter(mayRead).flatMap { folder in
            entries(folder).filter { $0.pathExtension == "jsonl" }.compactMap(conversation)
        }
    }

    private static func entries(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { folder.appending(path: $0) }
    }

    /// Nil for a file that isn't a conversation of the person's: a subagent's, a saved output, or a format it doesn't know.
    private static func conversation(_ file: URL) -> StoredConversation? {
        let marker = Data(#""cwd""#.utf8)
        let found = StoredConversationFile.first(in: file, maxBytes: maxBytes) { line in
            line.range(of: marker) == nil ? nil : try? JSONDecoder().decode(Line.self, from: line)
        }
        guard let found, found.value.sessionId != nil, found.value.isSidechain != true else { return nil }
        return StoredConversation(id: file.deletingPathExtension().lastPathComponent, folder: found.value.cwd, lastUsed: found.modified)
    }
}
