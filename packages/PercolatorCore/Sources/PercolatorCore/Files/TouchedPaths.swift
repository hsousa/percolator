import Foundation
import PercolatorProtocol

/// The absolute paths a conversation touched (ADR 0004, #474): what its tool calls read or wrote (the provider says, via
/// `AgentProvider.touchedPaths(in:)`) and what its assistant text names (markdown link and image targets, inline code).
/// Only absolute paths and `~/…` count: a relative one is the workspace's, which `files.*` reads anyway. Thinking and user
/// text never count.
enum TouchedPaths {
    /// A longer candidate is dropped (`PATH_MAX`).
    static let maxPathBytes = 4096

    /// `raw` as an absolute path in `lexical` form: `file://` URLs decoded (fragment and query dropped), `~/` expanded
    /// against `home`. Nil for anything else (relative, `~user`, empty, NUL or a line break, a `..`, over `maxPathBytes`).
    static func normalized(_ raw: String, home: String) -> String? {
        var path = raw.trimmingCharacters(in: .whitespaces)
        if path.lowercased().hasPrefix("file://") {
            guard let url = URL(string: path), url.isFileURL, !url.path.isEmpty else { return nil }
            path = url.path(percentEncoded: false)
        } else if path.hasPrefix("~/") {
            path = home + "/" + path.dropFirst(2)
        }
        guard path.hasPrefix("/"), path.utf8.count <= maxPathBytes, !path.contains(where: { $0 == "\0" || $0.isNewline }) else { return nil }
        return lexical(path)
    }

    /// `path` with empty and `.` components dropped (`/Users/u//a/./b` -> `/Users/u/a/b`); nil when it holds a `..`.
    /// Never folds `..` (through a symlink `link/..` is the parent of the link's TARGET) and never resolves a symlink.
    static func lexical(_ path: String) -> String? {
        let components = path.split(separator: "/").filter { $0 != "." }
        guard !components.contains("..") else { return nil }
        return "/" + components.joined(separator: "/")
    }

    /// Paths named in one assistant text block. A `path:line[:column]` mention counts as written and without the suffix.
    static func mentioned(in text: String, home: String) -> [String] {
        var found: [String] = []
        let candidates = text.matches(of: linkTarget).map { String($0.output.1 ?? $0.output.2 ?? "") }
            + text.matches(of: inlineCode).map { String($0.output.1) }
            + SpacedLinkDestination.all(in: text).map(\.destination)
        for candidate in candidates {
            guard let path = normalized(candidate, home: home) else { continue }
            found.append(path)
            if let match = path.firstMatch(of: lineSuffix) {
                found.append(String(path[..<match.range.lowerBound]))
            }
        }
        return found
    }

    /// Every path `items` touched: assistant text (`mentioned`) and tool inputs (`tool`, normalized here).
    static func scan(_ items: ArraySlice<ConversationItem>, home: String, tool: (ToolUse) -> [String]) -> Set<String> {
        items.reduce(into: Set<String>()) { $0.formUnion(paths(in: $1, home: home, tool: tool)) }
    }

    static func paths(in item: ConversationItem, home: String, tool: (ToolUse) -> [String]) -> Set<String> {
        guard case let .assistant(message) = item else { return [] }
        var paths = Set<String>()
        for block in message.blocks {
            switch block {
            case .text(let text): paths.formUnion(mentioned(in: text, home: home))
            case .toolUse(let use): paths.formUnion(tool(use).compactMap { normalized($0, home: home) })
            case .thinking, .other: break
            }
        }
        return paths
    }

    // `[label](target)` / `![alt](target)`: an angle-bracketed target may hold spaces; a bare one ends at a space
    // (title); one with bare spaces is `SpacedLinkDestination`'s.
    nonisolated(unsafe) private static let linkTarget = #/\]\((?:<([^>\n]+)>|([^)\s]+))/#
    nonisolated(unsafe) private static let inlineCode = #/`([^`\n]+)`/#
    nonisolated(unsafe) private static let lineSuffix = #/:\d+(?::\d+)?$/#
}

/// One agent's touched paths, kept up to date by rescanning only what may have changed since the last scan: the last
/// `rescanTail` items (streaming), and every earlier item still holding a tool call without its result (`open`: a
/// parallel subagent's call may get its input after many other items). A new hub `generation` (the conversation was
/// reloaded), another base index or fewer items than scanned (cleared) starts over. `older` holds the paths of the stored
/// rows below the hub's items (#869), read once per generation: those rows never change.
struct TouchedPathIndex: Sendable {
    static let rescanTail = 8

    private(set) var generation: UInt64?
    private(set) var baseIndex = 0
    private(set) var scanned = 0
    private(set) var paths: Set<String> = []
    /// Paths of the stored rows below the hub's items; nil until read for this generation.
    var older: Set<String>?
    /// Indices of items whose tool calls haven't all got a result yet.
    private(set) var open: Set<Int> = []

    mutating func update(with conversation: Conversation, generation: UInt64, home: String, tool: (ToolUse) -> [String]) {
        let items = conversation.items
        if generation != self.generation || conversation.baseIndex != baseIndex || items.count < scanned {
            self.generation = generation
            baseIndex = conversation.baseIndex
            scanned = 0
            paths = []
            older = nil
            open = []
        }
        let from = max(0, scanned - Self.rescanTail)
        var nowOpen = Set<Int>()
        for index in open.filter({ $0 < from }).sorted() + Array(from ..< items.count) {
            paths.formUnion(TouchedPaths.paths(in: items[index], home: home, tool: tool))
            if Self.isOpen(items[index], results: conversation.toolResults) { nowOpen.insert(index) }
        }
        open = nowOpen
        scanned = items.count
    }

    private static func isOpen(_ item: ConversationItem, results: [String: ToolResult]) -> Bool {
        ConversationWindow.toolUseIDs(in: item).contains { results[$0] == nil }
    }
}
