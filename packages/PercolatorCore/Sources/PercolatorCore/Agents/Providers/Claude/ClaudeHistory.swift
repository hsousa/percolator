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
        guard let handle = try? FileHandle(forReadingFrom: url) else { return Data() }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return Data() }
        guard size > UInt64(limit) else {
            guard (try? handle.seek(toOffset: 0)) != nil, let data = try? handle.readToEnd() else { return Data() }
            return data
        }
        // One byte before the cut: if it is a newline, the line at the cut is whole.
        guard (try? handle.seek(toOffset: size - UInt64(limit) - 1)) != nil, let data = try? handle.readToEnd(),
              let newline = data.firstIndex(of: 0x0A) else { return Data() }
        return Data(data[data.index(after: newline)...])
    }
}
