import Foundation
@_spi(Testing) import PercolatorStore

/// Made-up provider homes with conversations in them (#1728), as Claude Code and Codex write them.
enum ConversationStores {
    static let day: TimeInterval = 86_400

    /// `projects/<slug>/<id>.jsonl` in a Claude config directory, last written `days` after 1970.
    @discardableResult
    static func claude(
        _ config: URL, id: String, folder: String, days: Double = 1, sidechain: Bool = false, slug: String? = nil, lines: [String]? = nil
    ) throws -> URL {
        let name = slug ?? String(folder.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
        let directory = config.appending(path: "projects/\(name)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = (lines ?? [
            #"{"type":"queue-operation","operation":"enqueue","sessionId":"\#(id)","content":"a made-up prompt"}"#,
            #"{"parentUuid":null,"isSidechain":\#(sidechain),"cwd":\#(json(folder)),"sessionId":"\#(id)","type":"user","message":{"role":"user","content":"a made-up prompt"}}"#,
            #"{"isSidechain":false,"cwd":"/gone/later","sessionId":"\#(id)","type":"assistant","message":{}}"#,
        ]).joined(separator: "\n") + "\n"
        return try write(text, to: directory.appending(path: "\(id).jsonl"), days: days)
    }

    /// A rollout in a Codex home's `sessions/`.
    @discardableResult
    static func rollout(
        _ home: URL, id: String, folder: String, days: Double = 1, source: String = #""cli""#, in place: String = "sessions/2027/01/02", line: String? = nil
    ) throws -> URL {
        let directory = home.appending(path: place)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let meta = line ?? #"{"timestamp":"t","type":"session_meta","payload":{"id":"\#(id)","cwd":\#(json(folder)),"source":\#(source),"base_instructions":{"text":"x"}}}"#
        return try write(meta + "\n" + #"{"type":"response_item","payload":{}}"# + "\n", to: directory.appending(path: "rollout-2027-01-02T00-00-00-\(id).jsonl"), days: days)
    }

    struct Thread {
        var id: String
        var folder: String
        var days: Double = 1
        var source = "cli"
    }

    /// Codex's thread database.
    static func threads(_ home: URL, _ threads: [Thread], version: Int = 5, folderColumn: String = "cwd") throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let rows = threads.map { "INSERT INTO threads VALUES ('\($0.id)', \(Int($0.days * day)), '\($0.folder)', 'a made-up title', '\($0.source)');" }
        try ForeignDatabase.create(
            at: home.appending(path: "state_\(version).sqlite"),
            sql: "CREATE TABLE threads (id TEXT PRIMARY KEY, updated_at INTEGER NOT NULL, \(folderColumn) TEXT NOT NULL, title TEXT NOT NULL, source TEXT NOT NULL);" + rows.joined())
    }

    static func date(_ days: Double) -> Date { Date(timeIntervalSince1970: days * day) }

    private static func json(_ text: String) -> String { String(decoding: (try? JSONEncoder().encode(text)) ?? Data(), as: UTF8.self) }

    private static func write(_ text: String, to url: URL, days: Double) throws -> URL {
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: date(days)], ofItemAtPath: url.path)
        return url
    }
}
