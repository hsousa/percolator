import Foundation

/// The percolator MCP server as Codex is told about it (#258): `-c mcp_servers.<name>.command|args|env` overrides on
/// `codex app-server` and the hand-off's `codex resume` (verified on 0.166.0: `codex mcp get --json` reads them, a live
/// app-server's `mcpServerStatus/list` starts the server and lists its tools). Codex parses each value as TOML (a value
/// that doesn't parse is taken as a raw string), so every value is encoded here, never spliced.
///
/// No hint: `thread/start`'s `developerInstructions` (and `-c developer_instructions`) replace the person's own
/// `developer_instructions` from `config.toml` rather than adding to it (checked with `codex debug prompt-input`), so
/// Codex learns the tools from their descriptions alone.
enum CodexMcpOverrides {
    /// The `-c` pairs for `launch`; none for nil.
    static func arguments(for launch: McpServerLaunch?) -> [String] {
        guard let launch else { return [] }
        let prefix = "mcp_servers.\(CodexToml.key(launch.serverName))."
        return [
            "-c", prefix + "command=" + CodexToml.string(launch.command.path),
            "-c", prefix + "args=[]",
            "-c", prefix + "env=" + CodexToml.inlineTable(launch.env),
        ]
    }
}

/// The few TOML forms the overrides need.
enum CodexToml {
    /// A basic string: `"…"` with `\\`, `\"`, `\b \t \n \f \r` and every other control character (`\uXXXX`) escaped.
    static func string(_ value: String) -> String {
        var encoded = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": encoded += "\\\""
            case "\\": encoded += "\\\\"
            case "\u{08}": encoded += "\\b"
            case "\t": encoded += "\\t"
            case "\n": encoded += "\\n"
            case "\u{0C}": encoded += "\\f"
            case "\r": encoded += "\\r"
            case _ where scalar.value < 0x20 || scalar.value == 0x7F:
                encoded += String(format: "\\u%04X", scalar.value)
            default:
                encoded.unicodeScalars.append(scalar)
            }
        }
        return encoded + "\""
    }

    /// A key: bare when it is only `[A-Za-z0-9_-]` (and not empty), else a quoted `string`.
    static func key(_ value: String) -> String {
        let bare = !value.isEmpty && value.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte) || (0x41 ... 0x5A).contains(byte) || (0x61 ... 0x7A).contains(byte) || byte == 0x5F || byte == 0x2D
        }
        return bare ? value : string(value)
    }

    /// An inline table of strings, keys (always quoted) sorted: `{"A" = "x", "B" = "y"}` (`{}` when empty).
    static func inlineTable(_ values: [String: String]) -> String {
        "{" + values.sorted { $0.key < $1.key }.map { string($0.key) + " = " + string($0.value) }.joined(separator: ", ") + "}"
    }
}
