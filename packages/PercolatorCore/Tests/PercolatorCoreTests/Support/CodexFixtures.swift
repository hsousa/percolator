import Foundation
import Testing

/// Recorded `codex app-server` runs under `Fixtures/codex/` and the committed JSON schema of the tested version
/// (see `scripts/record-codex-fixture.sh`). Read from the source tree via #filePath; the folder is excluded from the
/// test target.
enum CodexFixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Fixtures/codex", directoryHint: .isDirectory)

    static let scenarios = [
        "approval-accept", "approval-decline", "auth-failure", "catalog", "interrupt", "mcp-approval-accept", "mcp-approval-decline", "name",
        "plan", "resume", "turn",
        "user-input",
    ]

    /// One recorded line: `out` is what the client sent, `in` what the server sent.
    struct Line {
        let direction: String
        let message: [String: Any]?
        let raw: String?

        var method: String? { message?["method"] as? String }
        var id: Any? { message?["id"] }
    }

    static func lines(_ name: String) throws -> [Line] {
        let text = try String(contentsOf: directory.appending(path: "\(name).jsonl"), encoding: .utf8)
        return try text.split(separator: "\n", omittingEmptySubsequences: true).map { line in
            let object = try #require(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            return Line(
                direction: object["dir"] as? String ?? "",
                message: object["msg"] as? [String: Any],
                raw: object["raw"] as? String
            )
        }
    }

    /// The methods one `oneOf` list of the schema bundle names (`ClientRequest`, `ServerNotification`, ...).
    static func schemaMethods(_ definition: String) throws -> Set<String> {
        let url = directory.appending(path: "schema/codex_app_server_protocol.schemas.json")
        let bundle = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let definitions = try #require(bundle["definitions"] as? [String: Any])
        let entry = try #require(definitions[definition] as? [String: Any])
        let variants = try #require(entry["oneOf"] as? [[String: Any]])
        return Set(variants.compactMap { variant in
            let method = (variant["properties"] as? [String: Any])?["method"] as? [String: Any]
            return (method?["enum"] as? [String])?.first
        })
    }
}
