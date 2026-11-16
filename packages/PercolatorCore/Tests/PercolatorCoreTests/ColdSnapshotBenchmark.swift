import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Time to first snapshot (#648): an agent whose conversation isn't in memory (evicted, or the daemon just started) is
/// subscribed to, its transcript read and rebuilt, the snapshot window cut and its frame encoded; then the same agent
/// warm (a session switch back). Opt-in, timing only:
/// `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorCore --filter ColdSnapshotBenchmark` (a debug build: compare runs,
/// not absolute numbers).
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct ColdSnapshotBenchmark {
    static let conversationID = "00000000-0000-4000-8000-0000000000cc"

    static func lines(_ count: Int, _ prefix: String) -> String {
        (0 ..< count).map { "\(prefix) line \($0): let value = compute(\($0)) // some trailing words" }.joined(separator: "\\n")
    }

    /// A synthetic coding-agent transcript (not a recorded fixture) of about `megabytes` MiB: per turn a prompt, a lead-in,
    /// a Read call with a long result, a Bash call with output, and a closing answer, in the line shapes `ClaudeAdapter`
    /// reads in transcript mode.
    static func transcript(megabytes: Int) -> Data {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func stamp(_ second: Int) -> String {
            (start + Double(second)).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        }
        let read = lines(800, "read")
        let output = lines(200, "out")
        let answer = String(repeating: "A longer explanation sentence with `code` and **bold**. ", count: 40)
        var text = ""
        var turn = 0
        while text.utf8.count < megabytes * 1024 * 1024 {
            let t = turn * 10
            text += #"{"type":"user","uuid":"u-\#(turn)","timestamp":"\#(stamp(t))","message":{"role":"user","content":"Prompt \#(turn): please fix the thing and explain why."}}"# + "\n"
            text += #"{"type":"assistant","timestamp":"\#(stamp(t + 1))","message":{"id":"msg_\#(turn)a","role":"assistant","content":[{"type":"text","text":"I'll look at the file first."}]}}"# + "\n"
            text += #"{"type":"assistant","timestamp":"\#(stamp(t + 2))","message":{"id":"msg_\#(turn)a","role":"assistant","content":[{"type":"tool_use","id":"toolu_r\#(turn)","name":"Read","input":{"file_path":"/src/file\#(turn).swift"}}]}}"# + "\n"
            text += #"{"type":"user","uuid":"r-\#(turn)","timestamp":"\#(stamp(t + 3))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_r\#(turn)","content":"\#(read)"}]},"toolUseResult":{"file":{"content":"\#(read)"}}}"# + "\n"
            text += #"{"type":"assistant","timestamp":"\#(stamp(t + 4))","message":{"id":"msg_\#(turn)b","role":"assistant","content":[{"type":"tool_use","id":"toolu_b\#(turn)","name":"Bash","input":{"command":"swift test"}}]}}"# + "\n"
            text += #"{"type":"user","uuid":"b-\#(turn)","timestamp":"\#(stamp(t + 5))","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_b\#(turn)","content":"\#(output)"}]},"toolUseResult":{"stdout":"\#(output)"}}"# + "\n"
            text += #"{"type":"assistant","timestamp":"\#(stamp(t + 6))","message":{"id":"msg_\#(turn)c","role":"assistant","content":[{"type":"text","text":"\#(answer)"}]}}"# + "\n"
            turn += 1
        }
        return Data(text.utf8)
    }

    static func ms(_ duration: Duration) -> String {
        String(format: "%.1f", duration / .milliseconds(1))
    }

    @Test func coldAndWarmTimeToFirstSnapshot() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let session = try await f.rootSession()
        let agent = session.agents[0].id
        try await f.store.updateSession(session.id) { $0.agents[0].conversationID = Self.conversationID }
        let url = f.transcriptURL(for: Self.conversationID)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let transcript = Self.transcript(megabytes: 30)
        try transcript.write(to: url)

        var cold: [Duration] = []
        var warm: [Duration] = []
        var bytes = 0
        var items = 0
        for _ in 0 ..< 5 {
            await f.agents.discardConversation(agent)
            for pass in 0 ..< 2 {
                let start = ContinuousClock.now
                let (snapshot, _) = try await f.agents.subscribe(agent)
                let frame = try Envelope.response(id: 1, .conversation(snapshot)).frame()
                let elapsed = ContinuousClock.now - start
                if pass == 0 { cold.append(elapsed) } else { warm.append(elapsed) }
                bytes = frame.payload.count
                items = snapshot.conversation.items.count
            }
        }
        cold.sort()
        warm.sort()
        // Paging back to the start of what the cold load read (Load earlier until it says no more), which loads the rest.
        var pages = 0
        let start = ContinuousClock.now
        let (snapshot, _) = try await f.agents.subscribe(agent)
        var before = snapshot.firstIndex
        var more = snapshot.hasMore
        while more {
            let page = try await f.agents.history(agent, before: before, limit: ConversationWindow.maxPageLimit)
            (before, more, pages) = (page.firstIndex, page.hasMore, pages + 1)
        }
        let paging = ContinuousClock.now - start
        print("""
        ColdSnapshotBenchmark: transcript \(transcript.count / 1024 / 1024) MiB, snapshot \(items) items, frame \(bytes / 1024) KiB
          cold median \(Self.ms(cold[2])) ms (min \(Self.ms(cold[0])), max \(Self.ms(cold[4])))
          warm median \(Self.ms(warm[2])) ms (min \(Self.ms(warm[0])), max \(Self.ms(warm[4])))
          paging to the start: \(pages) pages, \(Self.ms(paging)) ms, \(await f.agents.conversation(of: agent).items.count) items in memory
        """)
    }
}
