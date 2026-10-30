import Foundation
import PercolatorProtocol

/// Rebuilding a conversation from Claude's transcript (and the agent's `TurnLog`): pure, so it runs off the actor.
extension AgentSupervisor {
    /// A conversation rebuilt from Claude's transcript, with the context its last top-level reply held.
    struct RebuiltConversation {
        var conversation: Conversation
        var contextUsage: Int?
    }

    static func rebuildConversation(transcript: Data, turns: [TurnLog.Entry]) -> Conversation {
        rebuild(transcript: transcript, turns: turns).conversation
    }

    /// Folds the transcript lines and puts each recorded turn result (`turns`, oldest first) right after the last item
    /// whose line is no newer than it. A line without a timestamp counts as the previous line's time; results older than
    /// every timed line (a tail-cut transcript, or a conversation before `/clear`) are left out, and results at the same
    /// position keep their order.
    static func rebuild(transcript: Data, turns: [TurnLog.Entry]) -> RebuiltConversation {
        var conversation = Conversation()
        var adapter = ClaudeAdapter(mode: .transcript)
        // Per timed line: the item count after it, and the earliest timestamp from it to the end (non-decreasing, so a
        // binary search finds the last line no newer than a result even if Claude's timestamps aren't monotonic).
        var counts: [Int] = []
        var stamps: [Date] = []
        var previous: Date?
        let timed = !turns.isEmpty
        for line in transcript.split(separator: 0x0A) {
            // `decode` parses the timestamp anyway (it feeds `sentAt`), so there is no cheaper untimed path.
            let (outputs, timestamp) = adapter.decodeTranscriptLine(Data(line))
            for case let .event(event) in outputs {
                conversation.apply(event)
            }
            guard timed else { continue }
            guard let stamp = timestamp ?? previous else { continue }
            previous = stamp
            counts.append(conversation.items.count)
            stamps.append(stamp)
        }
        // A transcript has no `system/init`, so the composer's model/mode/effort come from its prompt and reply lines.
        if conversation.info == nil { conversation.info = adapter.transcriptSessionInfo }
        let contextUsage = adapter.transcriptContextUsage
        guard !stamps.isEmpty else { return RebuiltConversation(conversation: conversation, contextUsage: contextUsage) }
        // Assumes Claude never appends a line with an older timestamp after a later prompt: lines copied in on resume or
        // compaction would pull a result forward to before them. The rule follows the plan.
        var earliest = stamps
        for index in earliest.indices.dropLast().reversed() {
            earliest[index] = min(earliest[index], earliest[index + 1])
        }
        var insertions: [(position: Int, result: TurnResult)] = []
        for entry in turns {
            // The number of lines whose suffix minimum is <= the result's time; the last of them is the line it follows.
            var low = 0, high = earliest.count
            while low < high {
                let middle = (low + high) / 2
                if earliest[middle] <= entry.at { low = middle + 1 } else { high = middle }
            }
            guard low > 0 else { continue }
            insertions.append((counts[low - 1], entry.result))
        }
        // Back to front so earlier positions stay valid; at one position, the later result goes in first.
        for insertion in insertions.enumerated().sorted(by: { ($0.element.position, $0.offset) > ($1.element.position, $1.offset) }) {
            conversation.items.insert(.turnResult(insertion.element.result), at: insertion.element.position)
        }
        return RebuiltConversation(conversation: conversation, contextUsage: contextUsage)
    }

    /// Transcripts bigger than this are read from the end; older history is left out of the rebuilt view.
    static let transcriptReadLimit = 32 * 1024 * 1024

    /// The whole lines within the last `limit` bytes of `url` (all of it when it fits): never a fragment of a line cut at
    /// the start, and a line that starts exactly at the cut is kept.
    static func readTail(of url: URL, limit: Int = transcriptReadLimit) -> Data {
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
