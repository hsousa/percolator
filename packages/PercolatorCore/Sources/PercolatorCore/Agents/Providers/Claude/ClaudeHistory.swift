import Foundation
import PercolatorProtocol

/// `ClaudeAdapter(mode: .transcript)` over transcript lines: the events of each line, plus what the transcript shows of
/// the session and the context. One decoder per pass over a transcript; start a new one for a new file.
struct ClaudeTranscriptDecoder: Sendable {
    private var adapter = ClaudeAdapter(mode: .transcript)

    /// The agent events `line` holds and its timestamp (nil when the line has none).
    mutating func decode(line: Data) -> (events: [AgentEvent], timestamp: Date?) {
        let (outputs, timestamp) = adapter.decodeTranscriptLine(line)
        let events = outputs.compactMap { output -> AgentEvent? in
            if case let .event(event) = output { return event }
            return nil
        }
        return (events, timestamp)
    }

    /// The model, mode and effort the lines so far show (a transcript has no session start of its own).
    var sessionInfo: AgentSessionInfo? { adapter.transcriptSessionInfo }
    /// The tokens the context held after the last top-level reply seen so far.
    var contextUsage: Int? { adapter.transcriptContextUsage }
}

extension ClaudeTranscripts {
    /// Transcripts bigger than this are read from the end by default; older history is left out of the rebuilt view.
    static let readLimit = 32 * 1024 * 1024

    /// The history `transcript` (whole lines) holds: one record per line, decoded with a fresh decoder. Claude never writes
    /// its `result` line to the transcript, so the turn results come from the daemon's `TurnLog`.
    static func history(from transcript: Data) -> RebuiltHistory {
        var decoder = ClaudeTranscriptDecoder()
        var records: [HistoryRecord] = []
        for line in transcript.split(separator: 0x0A) {
            let (events, timestamp) = decoder.decode(line: Data(line))
            records.append(HistoryRecord(events: events, timestamp: timestamp))
        }
        return RebuiltHistory(records: records, info: decoder.sessionInfo, contextUsage: decoder.contextUsage, hasTurnResults: false)
    }

    /// The whole lines within the last `limit` bytes of `url` (all of it when it fits): never a fragment of a line cut at
    /// the start, and a line that starts exactly at the cut is kept.
    static func readTail(of url: URL, limit: Int = readLimit) -> Data {
        tailLines(of: url, limit: limit).data
    }

    /// `readTail`'s lines and the file offset they start at.
    private static func tailLines(of url: URL, limit: Int) -> (offset: UInt64, data: Data) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return (0, Data()) }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return (0, Data()) }
        guard size > UInt64(limit) else {
            guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.readToEnd() else { return (0, Data()) }
            return (0, data)
        }
        // One byte before the cut: if it is a newline, the line at the cut is whole.
        let from = size - UInt64(limit) - 1
        guard (try? handle.seek(toOffset: from)) != nil, let data = try? handle.readToEnd(),
              let newline = data.firstIndex(of: 0x0A) else { return (0, Data()) }
        let start = data.index(after: newline)
        return (from + UInt64(start - data.startIndex), Data(data[start...]))
    }

    /// The tail `readTail(limit:)` reads, split for a first view: the newest part starts at the first real prompt line
    /// (`ClaudeTranscriptFork.isRealPrompt`, so no turn is split) at or after `recent` bytes from the end, else (one turn
    /// longer than that) at the last one before; `older` is the byte range before it. Reading the whole tail is cheap,
    /// decoding it isn't. Whole, without `older`, when the tail fits `recent` or holds no real prompt past its first line.
    static func readRecent(of url: URL, limit: Int = readLimit, recent: Int) -> (recent: Data, older: OlderHistory?) {
        let (offset, tail) = tailLines(of: url, limit: limit)
        guard tail.count > recent, let cut = tail.withUnsafeBytes({ promptCut(in: $0, target: $0.count - recent) }), cut > 0 else {
            return (tail, nil)
        }
        return (Data(tail.dropFirst(cut)), OlderHistory(start: offset, end: offset + UInt64(cut)))
    }

    /// The offset of the first real prompt line starting at or after `target` in `bytes` (whole lines), else of the last
    /// one starting before it. Lines are found with `memchr` and only prompt-like ones are parsed: this runs over the whole
    /// `readLimit` tail on every cold load.
    private static func promptCut(in bytes: UnsafeRawBufferPointer, target: Int) -> Int? {
        guard let base = bytes.baseAddress, target > 0, target < bytes.count else { return nil }
        let count = bytes.count
        func lineEnd(from start: Int) -> Int {
            guard let newline = memchr(base + start, 0x0A, count - start) else { return count }
            return base.distance(to: UnsafeRawPointer(newline))
        }
        func isPrompt(_ start: Int) -> Bool {
            isRealPrompt(UnsafeRawBufferPointer(rebasing: bytes[start ..< lineEnd(from: start)]))
        }
        let first = bytes[target - 1] == 0x0A ? target : lineEnd(from: target) + 1
        var start = first
        while start < count {
            if isPrompt(start) { return start }
            start = lineEnd(from: start) + 1
        }
        // Back from the line holding `target`: the start of each earlier line is just past the newline before it.
        var end = first - 1
        while end > 0 {
            var index = end - 1
            while index > 0, bytes[index - 1] != 0x0A { index -= 1 }
            if isPrompt(index) { return index }
            end = index - 1
        }
        return nil
    }

    private static func isRealPrompt(_ line: UnsafeRawBufferPointer) -> Bool {
        guard let base = line.baseAddress else { return false }
        // Only prompt and command lines can be one; skips parsing the replies and tool results.
        func contains(_ needle: StaticString) -> Bool {
            memmem(base, line.count, needle.utf8Start, needle.utf8CodeUnitCount) != nil
        }
        guard contains(#""user""#) || contains(#""local_command""#), let object = ClaudeTranscriptFork.object(Data(line)) else { return false }
        return ClaudeTranscriptFork.isRealPrompt(object)
    }

    /// The lines `older` (from `readRecent`) names, while the transcript still holds them where they were: nil when it is
    /// gone, shorter, or the range no longer starts and ends at line boundaries.
    static func readOlder(of url: URL, _ older: OlderHistory) -> Data? {
        guard older.start < older.end, let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd(), size >= older.end else { return nil }
        // One byte before the start too: a newline there (or the file's start) says the range starts a line.
        let from = older.start == 0 ? 0 : older.start - 1
        guard (try? handle.seek(toOffset: from)) != nil, let data = try? handle.read(upToCount: Int(older.end - from)),
              data.count == Int(older.end - from), data.last == 0x0A else { return nil }
        guard older.start > 0 else { return data }
        guard data.first == 0x0A else { return nil }
        return Data(data.dropFirst())
    }

}
