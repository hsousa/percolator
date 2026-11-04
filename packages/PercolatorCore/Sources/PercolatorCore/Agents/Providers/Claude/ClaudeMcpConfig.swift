import Darwin
import Foundation
import os
import PercolatorProtocol

/// The percolator MCP server as Claude is told about it (#258): a `--mcp-config` file (the token stays out of argv) and
/// the hint appended to the system prompt (`ClaudeLaunch.appendedSystemPrompt`).
struct ClaudeMcpConfig: Sendable, Hashable {
    /// The written config file (`McpServerLaunch.configFile`).
    let file: URL
    let hint: String

    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "agents")

    /// `{"mcpServers":{<name>:{"command":<path>,"args":[],"env":{...}}}}`.
    static func json(for launch: McpServerLaunch) -> Data {
        let server: JSONValue = .object([
            "command": .string(launch.command.path), "args": .array([]), "env": .object(launch.env.mapValues { .string($0) }),
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(JSONValue.object(["mcpServers": .object([launch.serverName: server])]))) ?? Data()
    }

    /// Writes `launch`'s config file, 0600, created fresh (an existing file or link there is never written through);
    /// nil (the launch goes on without MCP, logged) when it can't be.
    static func write(_ launch: McpServerLaunch) -> ClaudeMcpConfig? {
        let path = launch.configFile.path
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            logger.error("Couldn't write MCP config \(path, privacy: .public): errno \(errno)")
            return nil
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: json(for: launch))
            try handle.close()
        } catch {
            logger.error("Couldn't write MCP config \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.removeItem(atPath: path)
            return nil
        }
        return ClaudeMcpConfig(file: launch.configFile, hint: launch.hint)
    }
}
