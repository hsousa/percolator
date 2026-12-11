import Foundation

/// Follows a transcript from its size at launch (#999). Claude Code doesn't lock a conversation, so the person can resume
/// it in their terminal while the daemon's process still holds the older context.
struct ClaudeOutsideTurns: OutsideTurnsWatch {
    private let transcript: URL
    /// The end of the last whole line read.
    private var offset: UInt64

    init(transcript: URL) {
        self.transcript = transcript
        offset = Self.endOfLastLine(in: transcript)
    }

    /// Where the file's last whole line ends, so one being written now is read later; 0 without a file.
    private static func endOfLastLine(in url: URL) -> UInt64 {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return 0 }
        defer { try? handle.close() }
        guard var end = try? handle.seekToEnd() else { return 0 }
        while end > 0 {
            let start = end - min(end, 64 * 1024)
            guard (try? handle.seek(toOffset: start)) != nil, let chunk = try? handle.read(upToCount: Int(end - start)) else { break }
            if let newline = chunk.lastIndex(of: UInt8(ascii: "\n")) {
                return start + UInt64(chunk.distance(from: chunk.startIndex, to: newline)) + 1
            }
            end = start
        }
        return end
    }

    mutating func sawOutsideTurns() -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: transcript) else { return false }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return false }
        // Rewritten shorter: follow it from its new end.
        guard size >= offset, (try? handle.seek(toOffset: offset)) != nil else {
            offset = size
            return false
        }
        var seen = false
        var unfinished = Data()
        while let chunk = try? handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            guard let newline = chunk.lastIndex(of: UInt8(ascii: "\n")) else {
                unfinished.append(chunk)
                continue
            }
            let whole = unfinished + chunk[...newline]
            offset += UInt64(whole.count)
            unfinished = Data(chunk[chunk.index(after: newline)...])
            seen = seen || whole.split(separator: UInt8(ascii: "\n")).contains { Self.isOutsideReply(Data($0)) }
        }
        return seen
    }

    private struct Line: Decodable {
        struct Message: Decodable { var model: String? }
        var type: String?
        var entrypoint: String?
        var isSidechain: Bool?
        var isMeta: Bool?
        var isCompactSummary: Bool?
        var message: Message?
    }

    /// A model's reply written by anything but an SDK launch (the daemon's own are `sdk-cli`, a terminal's `cli`). A
    /// terminal that was resumed and left writes lines too, but no reply.
    private static func isOutsideReply(_ data: Data) -> Bool {
        guard let line = try? JSONDecoder().decode(Line.self, from: data), line.type == "assistant",
              let entrypoint = line.entrypoint, !entrypoint.hasPrefix("sdk") else { return false }
        return line.isSidechain != true && line.isMeta != true && line.isCompactSummary != true
            && line.message?.model != "<synthetic>"
    }
}
