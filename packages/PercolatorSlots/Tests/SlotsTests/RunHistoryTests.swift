import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1)))
struct RunHistoryTests {
    let root = TempRoot()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func record(seq: UInt64, endedAt: Date, exit: Int32 = 0) -> RunRecord {
        RunRecord(
            pool: "xcode", seq: seq, pid: 42, label: "swift test", command: "swift test --package-path p", project: "percolator",
            worktree: "/w/ptr-1", weight: 2, budget: 4, usedAtAdmission: 1, jobs: 12, cores: 18,
            enqueuedAt: endedAt.addingTimeInterval(-100), admittedAt: endedAt.addingTimeInterval(-90), endedAt: endedAt, exit: exit,
            cpuSeconds: 321.5, peakMemoryBytes: 3 << 30, qos: "utility"
        )
    }

    @Test func qosIsOptionalAndTolerant() throws {
        let missing = #"{"pool":"xcode","seq":1,"endedAt":"2027-01-15T08:00:00.000Z"}"#
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: Data(missing.utf8)).qos == nil)
        let mistyped = #"{"pool":"xcode","seq":1,"endedAt":"2027-01-15T08:00:00.000Z","qos":3}"#
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: Data(mistyped.utf8)).qos == nil)
        #expect(try line(record(seq: 1, endedAt: now)).contains(#""qos":"utility""#))
    }

    func line(_ record: RunRecord) throws -> String { String(decoding: try StoreCoding.encoder().encode(record), as: UTF8.self) }

    @Test func recordRoundTripsThroughTheStoreCoding() throws {
        let original = record(seq: 7, endedAt: now)
        let decoded = try StoreCoding.decoder().decode(RunRecord.self, from: Data(try line(original).utf8))
        #expect(decoded == original)
        #expect(decoded.waitSeconds == 10)
        #expect(decoded.runSeconds == 90)
    }

    @Test func decodingDefaultsMissingAndMistypedFields() throws {
        let json = #"{"pool":"vm","seq":3,"endedAt":"2027-01-15T08:00:00.000Z","weight":"heavy","exit":"x","cpuSeconds":"?","future":true}"#
        let decoded = try StoreCoding.decoder().decode(RunRecord.self, from: Data(json.utf8))
        #expect(decoded.pool == "vm")
        #expect(decoded.seq == 3)
        #expect(decoded.weight == 1)
        #expect(decoded.exit == 0)
        #expect(decoded.cpuSeconds == nil)
        #expect(decoded.budget == nil)
        #expect(decoded.enqueuedAt == decoded.endedAt)
        #expect(decoded.runSeconds == 0)
        #expect(decoded.formatVersion == RunRecord.currentFormatVersion)
    }

    @Test(arguments: [#"{"seq":1,"endedAt":"2027-01-15T08:00:00Z"}"#, #"{"pool":"x","endedAt":"2027-01-15T08:00:00Z"}"#, #"{"pool":"x","seq":1}"#])
    func decodingRequiresPoolSeqAndEnd(_ json: String) {
        #expect(throws: (any Error).self) { try StoreCoding.decoder().decode(RunRecord.self, from: Data(json.utf8)) }
    }

    @Test func recordFromTicketCopiesItsFields() {
        let ticket = Ticket(
            seq: 9, pid: 77, pool: "xcode", weight: 2, project: "p", worktree: "/w", label: "l", command: "c",
            enqueuedAt: now, admittedAt: now.addingTimeInterval(5)
        )
        let made = RunRecord(
            ticket: ticket, startedAt: nil, budget: 4, usedAtAdmission: 2, jobs: 9, cores: 18, endedAt: now.addingTimeInterval(65), exit: 124,
            cpuSeconds: 1, peakMemoryBytes: 2
        )
        #expect(made.seq == 9 && made.pid == 77 && made.weight == 2 && made.label == "l" && made.command == "c")
        #expect(made.waitSeconds == 5 && made.runSeconds == 60 && made.exit == 124 && made.budget == 4 && made.usedAtAdmission == 2)
    }

    @Test func pruneDropsOldAndUndecodableLinesAndKeepsTheNewestInOrder() throws {
        let old = try line(record(seq: 1, endedAt: now.addingTimeInterval(-RunHistory.maxAge - 1)))
        let edge = try line(record(seq: 2, endedAt: now.addingTimeInterval(-RunHistory.maxAge)))
        let newer = try line(record(seq: 3, endedAt: now))
        let text = [old, "garbage", edge, "", "{}", newer].joined(separator: "\n")
        #expect(RunHistory.pruned(lines: text, now: now, keep: 10) == [edge, newer])
        #expect(RunHistory.pruned(lines: text, now: now, keep: 1) == [newer])
        #expect(RunHistory.pruned(lines: text, now: now, keep: 0).isEmpty)
    }

    @Test func pruneKeepsFieldsItDoesNotKnow() throws {
        let raw = try line(record(seq: 4, endedAt: now)).replacingOccurrences(of: "{", with: #"{"addedLater":[1,2],"#)
        #expect(RunHistory.pruned(lines: raw, now: now, keep: 5) == [raw])
    }

    @Test func appendCreatesTheFileAndReadsBackInOrder() throws {
        let history = RunHistory(root: root.url)
        #expect(history.records().isEmpty)
        try history.append(record(seq: 1, endedAt: now), now: now)
        try history.append(record(seq: 2, endedAt: now), now: now)
        #expect(history.records().map(\.seq) == [1, 2])
        #expect(SlotStore(root: root.url).history.file == root.url.appending(path: "history/runs.jsonl"))
    }

    @Test func appendOnlyAppendsWhileTheFileIsSmall() throws {
        let history = RunHistory(root: root.url)
        try history.append(record(seq: 1, endedAt: now), now: now)
        let later = now.addingTimeInterval(RunHistory.maxAge + 10)
        try history.append(record(seq: 2, endedAt: later), now: later)
        #expect(history.records().map(\.seq) == [1, 2], "under pruneAbove nothing is rewritten")
    }

    @Test func appendPrunesByAgeAndCountOncePastTheThreshold() throws {
        let history = RunHistory(root: root.url)
        try history.append(record(seq: 1, endedAt: now), now: now)
        let later = now.addingTimeInterval(RunHistory.maxAge + 10)
        try history.append(record(seq: 2, endedAt: later), now: later, pruneAbove: 0)
        #expect(history.records().map(\.seq) == [2])
        // Fill to the cap directly, then one more pruning append keeps exactly maxRecords.
        let lines = try (0..<RunHistory.maxRecords).map { try line(record(seq: UInt64(100 + $0), endedAt: later)) }
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: history.file)
        try history.append(record(seq: 9999, endedAt: later), now: later, pruneAbove: 0)
        let seqs = history.records().map(\.seq)
        #expect(seqs.count == RunHistory.maxRecords)
        #expect(seqs.first == 101)
        #expect(seqs.last == 9999)
    }

    @Test func aTornLastLineDoesNotSwallowTheNextRecord() throws {
        let history = RunHistory(root: root.url)
        try history.append(record(seq: 1, endedAt: now), now: now)
        let handle = try FileHandle(forWritingTo: history.file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"pool":"xcode","se"#.utf8))  // a crashed writer's half line
        try handle.close()
        try history.append(record(seq: 2, endedAt: now), now: now)
        #expect(history.records().map(\.seq) == [1, 2])
    }

    @Test func anOversizedFileStartsOverAtTheNextPrune() throws {
        let history = RunHistory(root: root.url)
        try FileManager.default.createDirectory(at: history.dir, withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: RunHistory.maxBytes + 1).write(to: history.file)
        #expect(history.records().isEmpty)
        try history.append(record(seq: 5, endedAt: now), now: now)
        #expect(history.records().map(\.seq) == [5])
    }

    @Test func anUnreadableFileIsLeftAloneAndTheAppendFails() throws {
        let history = RunHistory(root: root.url)
        try history.append(record(seq: 1, endedAt: now), now: now)
        let before = try Data(contentsOf: history.file)
        #expect(chmod(history.file.path, 0o200) == 0)  // write-only: appendable, not readable
        defer { chmod(history.file.path, 0o644) }
        #expect(throws: SlotError.self) { try history.append(self.record(seq: 2, endedAt: self.now), now: self.now, pruneAbove: 0) }
        #expect(chmod(history.file.path, 0o644) == 0)
        let after = try Data(contentsOf: history.file)
        #expect(after.starts(with: before), "the history was not replaced")
    }

    @Test func aHeldLockGivesUpWithinTheWait() throws {
        let history = RunHistory(root: root.url)
        try FileManager.default.createDirectory(at: history.dir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: history.dir.appending(path: ".lock").path, contents: nil)
        let holder = ForeignHolder(history.dir.appending(path: ".lock"))
        defer { holder.crash() }
        let start = Date()
        #expect(throws: SlotError.self) { try history.append(self.record(seq: 1, endedAt: self.now), now: self.now, lockWait: 0.2) }
        #expect(Date().timeIntervalSince(start) < TestTiming.prompt / .seconds(1), "gave up instead of waiting for the holder")
        #expect(history.records().isEmpty)
    }

    @Test func waitCountsFromTheRunsStartWhenKnown() {
        var early = record(seq: 1, endedAt: now)
        early.startedAt = early.enqueuedAt.addingTimeInterval(-50)
        #expect(early.waitSeconds == 60)
        let ticket = Ticket(
            seq: 9, pid: 77, pool: "xcode", weight: 1, project: "p", worktree: "/w", label: "l", command: "c",
            enqueuedAt: now, admittedAt: now.addingTimeInterval(5)
        )
        let made = RunRecord(
            ticket: ticket, startedAt: now.addingTimeInterval(-20), budget: 3, usedAtAdmission: 0, jobs: 18, cores: 18,
            endedAt: now.addingTimeInterval(65), exit: 0, cpuSeconds: nil, peakMemoryBytes: nil
        )
        #expect(made.waitSeconds == 25)
    }

    @Test func tableColumnsAlignWithWideCharacters() throws {
        var wide = record(seq: 1, endedAt: now)
        wide.label = "🚀é build"
        let rows = RunHistory.table([wide, record(seq: 2, endedAt: now)], timeZone: TimeZone(identifier: "UTC")!).split(separator: "\n")
        try #require(rows.count == 3)
        #expect(rows[1].contains("🚀é build"))
        // The column after the label starts at the same character offset on every row.
        let offsets = zip(rows, ["w/budget", "2/4", "2/4"]).compactMap { row, cell in
            row.range(of: cell).map { row.distance(from: row.startIndex, to: $0.lowerBound) }
        }
        #expect(offsets.count == 3 && Set(offsets).count == 1, "offsets \(offsets)")
    }

    @Test func tableShowsOneRowPerRecord() throws {
        let utc = TimeZone(identifier: "UTC")!
        let text = RunHistory.table([record(seq: 1, endedAt: now)], timeZone: utc)
        let lines = text.split(separator: "\n").map(String.init)
        try #require(lines.count == 2)
        #expect(lines[0].hasPrefix("ended"))
        let cells = lines[1].split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        #expect(cells == ["01-15", "08:00", "xcode", "percolator/ptr-1", "swift", "test", "2/4", "-", "10s", "1m30s", "0", "5m21s", "3.0G"])
        #expect(RunHistory.table([]) == "no runs recorded")
        var unknown = record(seq: 2, endedAt: now)
        unknown.budget = nil
        unknown.cpuSeconds = nil
        unknown.peakMemoryBytes = nil
        let unknownCells = RunHistory.table([unknown], timeZone: utc).split(separator: "\n")[1].split(separator: " ").map(String.init)
        #expect(unknownCells.suffix(7) == ["2/?", "-", "10s", "1m30s", "0", "?", "?"])
    }

    @Test func tableShowsEachRowsKeySuggestion() throws {
        var other = record(seq: 2, endedAt: now)
        other.label = "build"
        let suggestions = [WeightSuggestion.Key(record(seq: 1, endedAt: now)): 3]
        let lines = RunHistory.table([record(seq: 1, endedAt: now), other], suggestions: suggestions, timeZone: TimeZone(identifier: "UTC")!)
            .split(separator: "\n").map { $0.split(separator: " ").map(String.init) }
        try #require(lines.count == 3)
        #expect(lines[0].contains("sugg"))
        #expect(lines[1].suffix(6).first == "3")
        #expect(lines[2].suffix(6).first == "-")
    }

    @Test func failedTestsAreOptionalAndTolerant() throws {
        let missing = #"{"pool":"xcode","seq":1,"endedAt":"2027-01-15T08:00:00.000Z"}"#
        let bare = try StoreCoding.decoder().decode(RunRecord.self, from: Data(missing.utf8))
        #expect(bare.failedTests == nil && bare.failedTestCount == nil)
        let mistyped = #"{"pool":"xcode","seq":1,"endedAt":"2027-01-15T08:00:00.000Z","failedTests":"x","failedTestCount":"y"}"#
        let wrong = try StoreCoding.decoder().decode(RunRecord.self, from: Data(mistyped.utf8))
        #expect(wrong.failedTests == nil && wrong.failedTestCount == nil)
        var failing = record(seq: 1, endedAt: now, exit: 1)
        failing.failedTests = ["a()", "b()"]
        failing.failedTestCount = 3
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: Data(try line(failing).utf8)) == failing)
        #expect(!(try line(record(seq: 1, endedAt: now)).contains("failedTests")))
    }

    @Test func recordFromTicketTakesTheFailedTests() {
        let ticket = Ticket(
            seq: 1, pid: 2, pool: "xcode", weight: 1, project: "p", worktree: "/w", label: "test", command: "c", enqueuedAt: now, admittedAt: now
        )
        var failed = FailedTests()
        failed.add(.init(kind: .test, name: "a()", result: .failed))
        let record = RunRecord(
            ticket: ticket, startedAt: nil, budget: 3, usedAtAdmission: 0, jobs: 6, cores: 18, endedAt: now, exit: 1,
            cpuSeconds: nil, peakMemoryBytes: nil, failed: failed
        )
        #expect(record.failedTests == ["a()"] && record.failedTestCount == 1)
        let unknown = RunRecord(
            ticket: ticket, startedAt: nil, budget: 3, usedAtAdmission: 0, jobs: 6, cores: 18, endedAt: now, exit: 1,
            cpuSeconds: nil, peakMemoryBytes: nil
        )
        #expect(unknown.failedTests == nil && unknown.failedTestCount == nil)
    }

    @Test func tableListsFailedTestsUnderTheirRow() throws {
        var failing = record(seq: 1, endedAt: now, exit: 1)
        failing.failedTests = ["a()", "b()"]
        failing.failedTestCount = 5
        var none = record(seq: 2, endedAt: now)
        none.failedTests = []
        none.failedTestCount = 0
        let lines = RunHistory.table([failing, none], timeZone: TimeZone(identifier: "UTC")!).split(separator: "\n").map(String.init)
        try #require(lines.count == 4)
        #expect(lines[2] == "  failed 5: a(), b(), +3 more")
        #expect(lines[3].hasPrefix("01-15 08:00"))
    }

    @Test func historyEntryEncodesTheRecordPlusItsSuggestion() throws {
        let entry = RunHistory.Entry(record: record(seq: 1, endedAt: now), suggestedWeight: 2)
        let object = try #require(try JSONSerialization.jsonObject(with: try StoreCoding.encoder().encode(entry)) as? [String: Any])
        #expect(object["suggestedWeight"] as? Int == 2)
        #expect(object["label"] as? String == "swift test" && object["weight"] as? Int == 2)
        let bare = try #require(
            try JSONSerialization.jsonObject(with: try StoreCoding.encoder().encode(RunHistory.Entry(record: record(seq: 1, endedAt: now), suggestedWeight: nil)))
                as? [String: Any]
        )
        #expect(bare["suggestedWeight"] == nil)
        #expect(try StoreCoding.decoder().decode(RunRecord.self, from: try StoreCoding.encoder().encode(entry)) == record(seq: 1, endedAt: now))
    }

    @Test(arguments: [(UInt64(0), "0M"), (UInt64(512 << 20), "512M"), (UInt64(1536 << 20), "1.5G")])
    func memoryText(_ bytes: UInt64, _ text: String) {
        #expect(RunHistory.memory(bytes) == text)
    }
}
