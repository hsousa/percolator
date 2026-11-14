import Foundation
import PercolatorProtocol
import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct TurnLogTests {
    private static let host = HostID(rawValue: "h")

    private func makeLog() -> (TurnLog, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "turnlog-\(UUID().uuidString)", directoryHint: .isDirectory)
        return (TurnLog(directory: root.appending(path: "turns", directoryHint: .isDirectory)), root)
    }

    private func result(_ text: String, isError: Bool = false) -> TurnResult {
        TurnResult(isError: isError, subtype: isError ? "error_during_execution" : "success", text: text, durationMs: 12, costUSD: 0.5)
    }

    private func agent(_ local: String = "a") -> AgentID { AgentID(host: Self.host, local: local) }

    @Test func roundTripKeepsOrderAndFractionalSeconds() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = Date(timeIntervalSince1970: 1_800_000_000.123)
        let second = Date(timeIntervalSince1970: 1_800_000_005.456)
        try log.append(result("one"), at: first, for: agent())
        try log.append(result("two", isError: true), at: second, for: agent())
        let entries = log.read(agent())
        #expect(entries.map(\.result) == [result("one"), result("two", isError: true)])
        #expect(entries.map { ($0.at.timeIntervalSince1970 * 1000).rounded() } == [1_800_000_000_123, 1_800_000_005_456])
    }

    @Test func corruptAndPartialLinesAreSkipped() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        try log.append(result("good"), at: Date(timeIntervalSince1970: 1_800_000_000), for: agent())
        let url = try #require(log.url(for: agent()))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("not json\n{\"at\":\"nope\",\"result\":{}}\n{\"at\":\"2027-01-01T00:00:00.000Z\",\"result\":{\"isError\":\"x\"}}\n[1,2]\n".utf8))
        try handle.close()
        try log.append(result("after"), at: Date(timeIntervalSince1970: 1_800_000_010), for: agent())
        let partial = try FileHandle(forWritingTo: url)
        try partial.seekToEnd()
        try partial.write(contentsOf: Data("{\"at\":\"2027-01-01T00:00".utf8))
        try partial.close()
        #expect(log.read(agent()).map(\.result.text) == ["good", "after"])
    }

    @Test func appendAfterAPartialLineIsNotGluedToIt() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        try log.append(result("good"), at: Date(timeIntervalSince1970: 1_800_000_000), for: agent())
        let url = try #require(log.url(for: agent()))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("{\"at\":\"2027-01-01T00:00".utf8))
        try handle.close()
        try log.append(result("after"), at: Date(timeIntervalSince1970: 1_800_000_010), for: agent())
        #expect(log.read(agent()).map(\.result.text) == ["good", "after"])
    }

    @Test func unsafeIDsNeverTouchTheDisk() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        for local in ["../x", "", ".hidden", "a/b"] {
            let id = AgentID(host: Self.host, local: local)
            #expect(log.url(for: id) == nil)
            try log.append(result("x"), at: Date(), for: id)
            #expect(log.read(id).isEmpty)
            log.remove(id)
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func capKeepsTheNewest500() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        for index in 0 ..< 520 {
            try log.append(result("t\(index)"), at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)), for: agent())
        }
        let entries = log.read(agent())
        #expect(entries.count == 500)
        #expect(entries.first?.result.text == "t20")
        #expect(entries.last?.result.text == "t519")
        try log.append(result("last"), at: Date(timeIntervalSince1970: 1_800_001_000), for: agent())
        let after = log.read(agent())
        #expect(after.last?.result.text == "last")
        #expect(after.count == 500)
    }

    @Test func removeIsIdempotentAndDeletesTheFile() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        log.remove(agent())
        try log.append(result("x"), at: Date(), for: agent())
        let url = try #require(log.url(for: agent()))
        #expect(FileManager.default.fileExists(atPath: url.path))
        log.remove(agent())
        log.remove(agent())
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(log.read(agent()).isEmpty)
    }

    @Test func missingDirectoryReadsAsEmpty() {
        let (log, _) = makeLog()
        #expect(log.read(agent()).isEmpty)
    }

    @Test func concurrentAppendsAreAllKept() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = agent()
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            try? log.append(result("c\(index)"), at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)), for: id)
        }
        let texts = log.read(id).compactMap(\.result.text)
        #expect(texts.count == 64)
        #expect(Set(texts).count == 64)
    }

    @Test func concurrentAppendsRacingATrimLoseNone() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let id = agent()
        for index in 0 ..< 590 {
            try log.append(result("old\(index)"), at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)), for: id)
        }
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            try? log.append(result("new\(index)"), at: Date(timeIntervalSince1970: 1_800_001_000 + Double(index)), for: id)
        }
        let texts = log.read(id).compactMap(\.result.text)
        #expect(texts.count == 500)
        #expect(Set(texts.filter { $0.hasPrefix("new") }).count == 64)
    }

    @Test func appendThrowsWhenThePathIsADirectory() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(log.url(for: agent("dir")))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) {
            try log.append(result("x"), at: Date(), for: agent("dir"))
        }
        try log.append(result("ok"), at: Date(), for: agent("other"))
        #expect(log.read(agent("other")).map(\.result.text) == ["ok"])
        #expect(log.read(agent("dir")).isEmpty)
    }

    @Test func trimAtTheThresholdKeepsExactlyTheNewest500() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(log.url(for: agent()))
        func lineCount() throws -> Int { try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count }
        for index in 0 ..< 600 {
            try log.append(result("t\(index)"), at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)), for: agent())
        }
        #expect(try lineCount() == 600)
        try log.append(result("t600"), at: Date(timeIntervalSince1970: 1_800_000_600), for: agent())
        #expect(try lineCount() == 500)
        let entries = log.read(agent())
        #expect(entries.first?.result.text == "t101")
        #expect(entries.last?.result.text == "t600")
    }

    /// The trim's newline gate (#610) counts corrupt lines too: past `trimThreshold` newlines the decode still decides.
    @Test func corruptLinesPastTheThresholdDoNotTrimValidOnes() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(log.url(for: agent()))
        for index in 0 ..< 550 {
            try log.append(result("t\(index)"), at: Date(timeIntervalSince1970: 1_800_000_000 + Double(index)), for: agent())
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(String(repeating: "garbage\n", count: 100).utf8))
        try handle.close()
        try log.append(result("t550"), at: Date(timeIntervalSince1970: 1_800_000_550), for: agent())
        // 651 newlines, 551 valid lines: no trim, every valid line and the garbage stay.
        #expect(try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count == 651)
        let entries = log.read(agent())
        #expect(entries.count == 500)
        #expect(entries.last?.result.text == "t550")
    }

    @Test func newlineCountCountsEveryNewline() {
        #expect(TurnLog.newlineCount(Data()) == 0)
        #expect(TurnLog.newlineCount(Data("no newline".utf8)) == 0)
        #expect(TurnLog.newlineCount(Data("\n".utf8)) == 1)
        #expect(TurnLog.newlineCount(Data("a\n\nb\nc".utf8)) == 3)
        #expect(TurnLog.newlineCount(Data(repeating: 0x0A, count: 4096)) == 4096)
    }

    @Test func aFileOverEightMiBStillReadsTheNewestRecords() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        try log.append(result("old"), at: Date(timeIntervalSince1970: 1_800_000_000), for: agent())
        let url = try #require(log.url(for: agent()))
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0x78, count: 9 * 1024 * 1024))
        try handle.close()
        try log.append(result("newest"), at: Date(timeIntervalSince1970: 1_800_000_010), for: agent())
        let texts = log.read(agent()).map(\.result.text)
        #expect(texts.last == "newest")
        #expect(!texts.contains("old"))
    }

    // MARK: Idle compaction (#449)

    private static let idle = TurnLog.IdleCompaction(
        notice: AgentNotice(id: "b1", level: .info, text: "Compacted while idle · 230k → 12k tokens"), prompt: "/compact"
    )

    @Test func aTurnKeepsItsCacheTTL() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        try log.append(result("one"), at: Date(timeIntervalSince1970: 1_800_000_000), cacheTTL: 3600, for: agent())
        try log.append(result("two"), at: Date(timeIntervalSince1970: 1_800_000_001), for: agent())
        #expect(log.read(agent()).map(\.cacheTTL) == [3600, nil])
    }

    @Test func idleCompactionsReadApartFromTurns() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        try log.append(result("one"), at: Date(timeIntervalSince1970: 1_800_000_000), cacheTTL: 3600, for: agent())
        try log.append(Self.idle, at: Date(timeIntervalSince1970: 1_800_003_240), for: agent())
        try log.append(result("two"), at: Date(timeIntervalSince1970: 1_800_004_000), for: agent())
        #expect(log.read(agent()).map(\.result.text) == ["one", "two"])
        let compactions = log.readIdleCompactions(agent())
        #expect(compactions.map(\.compaction) == [Self.idle])
        #expect(compactions.map { ($0.at.timeIntervalSince1970 * 1000).rounded() } == [1_800_003_240_000])
    }

    @Test func anOlderDaemonsLineReadsAsATurnWithNoTTL() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(log.url(for: agent()))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"at":"2027-01-15T08:00:00.000Z","result":{"isError":false,"subtype":"success","text":"old"}}"#.utf8).write(to: url)
        #expect(log.read(agent()).map(\.result.text) == ["old"])
        #expect(log.read(agent()).map(\.cacheTTL) == [nil])
        #expect(log.readIdleCompactions(agent()).isEmpty)
    }

    @Test func hostileLinesAreSkippedOrReadAsUnknown() throws {
        let (log, root) = makeLog()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = try #require(log.url(for: agent()))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let lines = [
            // Neither a result nor a compaction: nothing.
            #"{"at":"2027-01-15T08:00:00.000Z"}"#,
            #"{"at":"2027-01-15T08:00:00.000Z","idleCompaction":{"notice":{"level":"info"}}}"#,
            #"{"at":"2027-01-15T08:00:00.000Z","idleCompaction":"x"}"#,
            // A TTL nothing writes with is unknown; a wrong-typed one drops the line.
            #"{"at":"2027-01-15T08:00:01.000Z","result":{"isError":false,"subtype":"success","text":"neg"},"cacheTTL":-5}"#,
            #"{"at":"2027-01-15T08:00:02.000Z","result":{"isError":false,"subtype":"success","text":"str"},"cacheTTL":"1h"}"#,
        ]
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        #expect(log.read(agent()).map(\.result.text) == ["neg"])
        #expect(log.read(agent()).map(\.cacheTTL) == [nil])
        #expect(log.readIdleCompactions(agent()).isEmpty)
    }
}
