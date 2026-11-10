import Foundation

/// A new Claude transcript that continues a conversation from one of its replies (#147): the source's lines before the
/// first real prompt after the reply's last line (a finished last turn keeps everything), with `sessionId`, `cwd` and
/// `gitBranch` rewritten where a line has them and `last-prompt` lines dropped; written atomically under the destination
/// config dir. The daemon writes it itself (not `--fork-session`): it mints the id, and the file is testable without a token.
enum ClaudeTranscriptFork {
    struct Destination: Hashable, Sendable {
        var sessionID: String
        var cwd: URL
        /// Written into lines that carry `gitBranch`; nil leaves them alone.
        var branch: String?
        /// The account's Claude config dir (`ClaudeTranscripts.configDirectory`).
        var configDirectory: URL

        /// `<config>/projects/<folder>/<sessionID>.jsonl`, the folder named by Claude's rule for `cwd`. Claude shortens
        /// names over `ClaudeTranscripts.maxFolderNameLength` with a hash this can't compute: such a fork is found by
        /// Percolator but maybe not by `claude --resume`.
        var url: URL {
            configDirectory.appending(path: "projects", directoryHint: .isDirectory)
                .appending(path: ClaudeTranscripts.folderName(forWorkspace: cwd), directoryHint: .isDirectory)
                .appending(path: "\(sessionID).jsonl")
        }
    }

    enum Failure: Error, Equatable {
        case unreadable
        /// No assistant line carries the message id.
        case messageNotFound
        /// The reply's turn is the conversation's last and still running.
        case turnOpen
    }

    enum Cut: Equatable {
        case notFound
        case open
        /// The number of leading lines kept.
        case keep(Int)
    }

    private static let newline = Data("\n".utf8)

    /// The file's lines, raw (a trailing newline makes no empty last line). A last line without its newline that isn't
    /// JSON is a write the CLI hasn't finished (torn): dropped, so the fork never ends in half a record.
    static func lines(of data: Data) -> [Data] {
        var lines = data.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false).map { Data($0) }
        if lines.last?.isEmpty == true {
            lines.removeLast()
        } else if let last = lines.last, (try? JSONSerialization.jsonObject(with: last)) == nil {
            lines.removeLast()
        }
        return lines
    }

    private static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    static func cut(_ lines: [Data], messageID: String, turnOpen: Bool) -> Cut {
        let objects = lines.map(object)
        let carrier = objects.lastIndex { object in
            object?["type"] as? String == "assistant" && object?["isSidechain"] as? Bool != true
                && (object?["message"] as? [String: Any])?["id"] as? String == messageID
        }
        guard let carrier else { return .notFound }
        guard var next = objects[(carrier + 1)...].firstIndex(where: { $0.map(isRealPrompt) ?? false }) else {
            return turnOpen ? .open : .keep(lines.count)
        }
        // The dropped prompt's queue-operation lines (the enqueue carries its text) go with it.
        while next - 1 > carrier, objects[next - 1]?["type"] as? String == "queue-operation" { next -= 1 }
        return .keep(next)
    }

    /// A line the transcript `ClaudeAdapter` shows as a top-level prompt row, by its rules: a non-sidechain, non-meta,
    /// non-compact-summary user line whose content is a string, or an array with a text block anywhere (a `[tool_result, text]` line too),
    /// that isn't local-command output or injected context (`ClaudeAdapter.injectedNotice`); or a non-sidechain `system`/`local_command` line holding a bare `/name args`
    /// (an unavailable slash command). The UI marks the reply before such a row as a fork point, so the cut must agree.
    static func isRealPrompt(_ object: [String: Any]) -> Bool {
        guard object["isSidechain"] as? Bool != true else { return false }
        if object["type"] as? String == "system" {
            guard object["subtype"] as? String == "local_command", let content = object["content"] as? String else { return false }
            return ClaudeAdapter.bareSlashCommand(content) != nil
        }
        guard object["type"] as? String == "user", object["isMeta"] as? Bool != true, object["isCompactSummary"] as? Bool != true,
              let message = object["message"] as? [String: Any] else { return false }
        let taskNotification = (object["origin"] as? [String: Any])?["kind"] as? String == ClaudeAdapter.taskNotificationOrigin
        func isPrompt(_ text: String) -> Bool {
            !ClaudeAdapter.isLocalCommandOutput(text) && ClaudeAdapter.injectedNotice(text, taskNotification: taskNotification) == nil
        }
        if let text = message["content"] as? String { return isPrompt(text) }
        guard let blocks = message["content"] as? [[String: Any]] else { return false }
        return blocks.contains { block in block["type"] as? String == "text" && isPrompt(block["text"] as? String ?? "") }
    }

    /// `lines` without the `queue-operation` enqueues no kept `dequeue`/`remove` answers (paired in order, oldest
    /// first): a prompt queued during the kept turn but sent after the cut would otherwise leave its text in the fork.
    static func droppingUnmatchedEnqueues(_ lines: [Data]) -> [Data] {
        var pending: [Int] = []
        for (index, line) in lines.enumerated() {
            guard let object = object(line), object["type"] as? String == "queue-operation" else { continue }
            switch object["operation"] as? String {
            case "enqueue": pending.append(index)
            case "dequeue", "remove": if !pending.isEmpty { pending.removeFirst() }
            default: break
            }
        }
        let unmatched = Set(pending)
        return lines.enumerated().filter { !unmatched.contains($0.offset) }.map(\.element)
    }

    /// `"sessionId"`, `"cwd"`, `"gitBranch"` with a JSON string value, for lines JSONSerialization can't parse.
    private static let stringFields = try? NSRegularExpression(pattern: #""(sessionId|cwd|gitBranch)"(\s*:\s*)"(?:[^"\\]|\\.)*""#)

    /// Replaces the three keys' string values in place in a line that isn't parseable JSON (e.g. an escaped lone
    /// surrogate), so a stale session id never survives; other text, and a line that isn't UTF-8, stays as is.
    private static func rewriteText(_ line: Data, for destination: Destination) -> Data {
        guard let text = String(data: line, encoding: .utf8), let stringFields else { return line }
        let source = text as NSString
        var result = text
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        for match in stringFields.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let key = source.substring(with: match.range(at: 1))
            let value: String? = switch key {
            case "sessionId": destination.sessionID
            case "cwd": destination.cwd.canonicalized.path
            default: destination.branch
            }
            guard let value, let encoded = try? encoder.encode(value), let range = Range(match.range, in: result) else { continue }
            result.replaceSubrange(range, with: "\"\(key)\"\(source.substring(with: match.range(at: 2)))\(String(decoding: encoded, as: UTF8.self))")
        }
        return Data(result.utf8)
    }

    static func rewrite(_ lines: ArraySlice<Data>, for destination: Destination) throws -> Data {
        var output = Data()
        for line in lines {
            guard var object = object(line) else {
                output.append(rewriteText(line, for: destination))
                output.append(newline)
                continue
            }
            if object["type"] as? String == "last-prompt" { continue }
            if object["sessionId"] != nil { object["sessionId"] = destination.sessionID }
            if object["cwd"] != nil { object["cwd"] = destination.cwd.canonicalized.path }
            if object["gitBranch"] != nil, let branch = destination.branch { object["gitBranch"] = branch }
            output.append(try JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]))
            output.append(newline)
        }
        return output
    }

    /// Which of the source's turn results the kept lines own: all when nothing was cut, else those before the first dropped
    /// prompt's `timestamp` (a result is logged when its turn ends, before the next prompt), none when it has no time.
    static func keptTurnResults(_ lines: [Data], kept: Int) -> ConversationFork.KeptTurnResults {
        guard kept < lines.count else { return .all }
        guard let prompt = lines[kept...].lazy.compactMap(object).first(where: isRealPrompt),
              let stamp = (prompt["timestamp"] as? String).flatMap(ClaudeAdapter.timestamp) else { return .none }
        return .before(stamp)
    }

    /// `forked`'s file.
    @discardableResult
    static func fork(
        source: URL, messageID: String, turnOpen: Bool, destination: Destination,
        write: (Data, URL) throws -> Void = { data, url in try data.write(to: url) }
    ) throws -> URL {
        try forked(source: source, messageID: messageID, turnOpen: turnOpen, destination: destination, write: write).url
    }

    /// Writes the fork and returns its URL and the source turn results it keeps (`keptTurnResults`). `write` writes the
    /// temp file (tests inject a failure); the temp file is renamed into place, and removed on any failure, so a partial
    /// transcript never exists under the real name.
    static func forked(
        source: URL, messageID: String, turnOpen: Bool, destination: Destination,
        write: (Data, URL) throws -> Void = { data, url in try data.write(to: url) }
    ) throws -> (url: URL, turnResults: ConversationFork.KeptTurnResults) {
        guard let data = try? Data(contentsOf: source) else { throw Failure.unreadable }
        let all = lines(of: data)
        let kept: Int
        switch cut(all, messageID: messageID, turnOpen: turnOpen) {
        case .notFound: throw Failure.messageNotFound
        case .open: throw Failure.turnOpen
        case .keep(let count): kept = count
        }
        let output = try rewrite(droppingUnmatchedEnqueues(Array(all[..<kept]))[...], for: destination)
        let target = destination.url
        let folder = target.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".\(destination.sessionID).\(UUID().uuidString.prefix(8)).tmp")
        do {
            try write(output, temp)
            try FileManager.default.moveItem(at: temp, to: target)
        } catch {
            try? FileManager.default.removeItem(at: temp)
            throw error
        }
        return (target, keptTurnResults(all, kept: kept))
    }
}
