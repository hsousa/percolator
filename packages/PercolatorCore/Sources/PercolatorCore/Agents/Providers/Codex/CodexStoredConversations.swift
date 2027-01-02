import Foundation
internal import PercolatorStore

/// The conversations in a Codex home with the folder each ran in (#1728): its thread database (`state_<n>.sqlite`), which
/// also knows the rollouts Codex compressed, else the plain rollout files. Only ids, folders, dates and what started a
/// thread are read, never titles or messages.
enum CodexStoredConversations {
    /// A rollout's first line holds the whole system prompt.
    static let maxBytes = 1 << 20

    static func read(in home: URL, mayRead: (URL) -> Bool) -> [StoredConversation] {
        guard mayRead(home) else { return [] }
        let threads = database(in: home).flatMap { mayRead($0) ? threads($0) : nil } ?? []
        return threads.isEmpty ? rollouts(in: home, mayRead: mayRead) : threads
    }

    /// The newest schema's file: Codex leaves older ones behind.
    private static func database(in home: URL) -> URL? {
        func version(_ name: String) -> Int? {
            guard name.hasPrefix("state_"), name.hasSuffix(".sqlite") else { return nil }
            return Int(name.dropFirst("state_".count).dropLast(".sqlite".count))
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        return names.compactMap { name in version(name).map { ($0, name) } }.max { $0.0 < $1.0 }.map { home.appending(path: $0.1) }
    }

    /// Nil when the table isn't as expected.
    private static func threads(_ database: URL) -> [StoredConversation]? {
        guard let rows = try? ForeignDatabase.rows(at: database, sql: "SELECT id, cwd, updated_at, source FROM threads") else { return nil }
        return rows.compactMap { row in
            guard let id = row[0], let folder = row[1], let updated = row[2].flatMap(Double.init), isPersons(row[3]) else { return nil }
            return StoredConversation(id: id, folder: folder, lastUsed: Date(timeIntervalSince1970: updated))
        }
    }

    /// The person's own threads have a word as `source` (`cli`, `vscode`, `exec`) or name another app (`{"custom":"chatgpt"}`);
    /// any other object is a thread Codex or another thread started (`{"subagent":…}`).
    private static func isPersons(_ source: String?) -> Bool {
        guard let source, source.hasPrefix("{") else { return true }
        return (try? JSONDecoder().decode(OtherApp.self, from: Data(source.utf8))) != nil
    }

    private struct OtherApp: Decodable { var custom: String }

    private struct Meta: Decodable {
        struct Payload: Decodable {
            var id: String
            var cwd: String
            var isPersons: Bool

            enum CodingKeys: String, CodingKey { case id, cwd, source }

            init(from decoder: any Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                id = try container.decode(String.self, forKey: .id)
                cwd = try container.decode(String.self, forKey: .cwd)
                // A word, null or nothing, or another app.
                isPersons = (try? container.decodeIfPresent(String.self, forKey: .source)) != nil
                    || !container.contains(.source) || (try? container.decodeNil(forKey: .source)) == true
                    || (try? container.decode(OtherApp.self, forKey: .source)) != nil
            }
        }

        var type: String
        var payload: Payload
    }

    private static func rollouts(in home: URL, mayRead: (URL) -> Bool) -> [StoredConversation] {
        ["sessions", "archived_sessions"].flatMap { folder -> [StoredConversation] in
            let root = home.appending(path: folder, directoryHint: .isDirectory)
            guard mayRead(root), let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
            return walker.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasPrefix("rollout-") && $0.pathExtension == "jsonl" }.compactMap(rollout)
        }
    }

    private static func rollout(_ file: URL) -> StoredConversation? {
        // The first line says it or nothing does.
        let first = StoredConversationFile.first(in: file, maxBytes: maxBytes) { Optional($0) }
        guard let first, let meta = try? JSONDecoder().decode(Meta.self, from: first.value), meta.type == "session_meta", meta.payload.isPersons
        else { return nil }
        return StoredConversation(id: meta.payload.id, folder: meta.payload.cwd, lastUsed: first.modified)
    }
}
