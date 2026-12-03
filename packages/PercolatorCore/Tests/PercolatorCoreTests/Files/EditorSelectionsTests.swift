import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Holders' selections in the daemon's buffers (#1174): kept per holder, carried through every later op, read newest first.
@Suite(.timeLimit(.minutes(1))) struct EditorSelectionsTests {
    typealias Rig = EditorBuffersTests.Rig
    static let session = EditorBuffersTests.session

    private static func select(_ rig: Rig, _ hold: EditorHold, revision: Int, _ location: Int, _ length: Int = 0) async throws {
        let buffer = try #require(hold.opened.buffer)
        let params = EditorSelectParams(
            sessionID: session, bufferID: buffer.bufferID, epoch: buffer.epoch, revision: revision, location: location, length: length
        )
        try await rig.editors.select(params, holder: try #require(hold.holder))
    }

    private static func code(_ work: () async throws -> some Any) async -> ProtocolError.Code? {
        do {
            _ = try await work()
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return nil
        }
    }

    @Test func noSelectionsUntilOneIsReported() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hold = try await rig.open(try rig.write("a.txt", "abc"))
        #expect(await rig.editors.selections(session: Self.session).selections.isEmpty)
        try await rig.close(hold)
    }

    @Test func aReportReadsBackWithPathLinesAndText() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hold = try await rig.open(try rig.write("a.txt", "one\ntwo\nthree"))
        try await Self.select(rig, hold, revision: 0, 5, 5)
        let infos = await rig.editors.selections(session: Self.session).selections
        #expect(infos == [EditorSelectionInfo(
            path: "a.txt", revision: 0, location: 5, length: 5, range: EditorLineRange(line: 2, column: 2, endLine: 3, endColumn: 3),
            text: "wo\nth", current: true
        )])
        // Another session sees none of it.
        let other = SessionID(host: HostID(rawValue: "h"), local: "other")
        #expect(await rig.editors.selections(session: other).selections.isEmpty)
        try await rig.close(hold)
    }

    @Test func theSelectionFollowsLaterEdits() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "hello world")
        let person = try await rig.open(file)
        let agent = try await rig.open(file)
        try await Self.select(rig, person, revision: 0, 6, 5)
        // Someone else types before the selection: it moves right, keeps "world".
        _ = try await rig.edit(agent, base: 0, [TextOp(offset: 0, length: 0, text: ">> ")])
        var info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.location == 9 && info.length == 5 && info.text == "world" && info.revision == 1)
        // A replacement over its start: the start lands after the replacement.
        _ = try await rig.edit(agent, base: 1, [TextOp(offset: 8, length: 3, text: "W")])
        info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.text == "rld")
        try await rig.close(person)
        try await rig.close(agent)
    }

    @Test func aReportAgainstAnOlderRevisionIsCarriedForward() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abc")
        let person = try await rig.open(file)
        let other = try await rig.open(file)
        _ = try await rig.edit(other, base: 0, [TextOp(offset: 0, length: 0, text: "xx")])
        // The person's caret before "c" at revision 0 is before "c" now.
        try await Self.select(rig, person, revision: 0, 2)
        let info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.location == 4 && info.length == 0 && info.text.isEmpty)
        try await rig.close(person)
        try await rig.close(other)
    }

    @Test func diskChangesCarryTheSelectionToo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "line\n")
        let hold = try await rig.open(file)
        let bufferID = try #require(hold.opened.buffer?.bufferID)
        try await Self.select(rig, hold, revision: 0, 1, 2)
        try Data("top\nline\n".utf8).write(to: file)
        await rig.editors.checkDisk(bufferID: bufferID)
        let info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.text == "in" && info.range == EditorLineRange(line: 2, column: 2, endLine: 2, endColumn: 4))
        try await rig.close(hold)
    }

    @Test func newestReportFirstAndCurrent() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let first = try await rig.open(try rig.write("a.txt", "aaa"))
        let second = try await rig.open(try rig.write("b.txt", "bbb"))
        try await Self.select(rig, first, revision: 0, 1)
        try await Self.select(rig, second, revision: 0, 2)
        var infos = await rig.editors.selections(session: Self.session).selections
        #expect(infos.map(\.path) == ["b.txt", "a.txt"])
        #expect(infos.map(\.current) == [true, nil])
        // Focus back in the first editor: its report is the newest again.
        try await Self.select(rig, first, revision: 0, 1)
        infos = await rig.editors.selections(session: Self.session).selections
        #expect(infos.map(\.path) == ["a.txt", "b.txt"])
        try await rig.close(first)
        try await rig.close(second)
    }

    @Test func aClosedHolderTakesItsSelectionWithIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abc")
        let first = try await rig.open(file)
        let second = try await rig.open(file)
        try await Self.select(rig, first, revision: 0, 1)
        try await Self.select(rig, second, revision: 0, 2)
        try await rig.close(second)
        let infos = await rig.editors.selections(session: Self.session).selections
        #expect(infos.map(\.location) == [1])
        #expect(infos.first?.current == true)
        try await rig.close(first)
        #expect(await rig.editors.selections(session: Self.session).selections.isEmpty)
    }

    @Test func aRangePastTheTextClamps() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hold = try await rig.open(try rig.write("a.txt", "abc"))
        try await Self.select(rig, hold, revision: 0, 2, 50)
        var info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.location == 2 && info.length == 1 && info.text == "c")
        try await Self.select(rig, hold, revision: 0, 90, 5)
        info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.location == 3 && info.length == 0)
        try await rig.close(hold)
    }

    /// An edge inside a surrogate pair moves to the pair's start: the text never holds half an emoji.
    @Test func anEdgeInsideAPairMovesToItsStart() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let hold = try await rig.open(try rig.write("a.txt", "ab😀cd"))
        try await Self.select(rig, hold, revision: 0, 3, 2)
        let info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.location == 2 && info.length == 3 && info.text == "😀c")
        try await rig.close(hold)
    }

    @Test func longSelectionsAreCut() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let text = String(repeating: "x", count: EditorSelectionInfo.maxTextUnits + 10)
        let hold = try await rig.open(try rig.write("a.txt", text))
        try await Self.select(rig, hold, revision: 0, 0, text.utf16.count)
        let info = try #require(await rig.editors.selections(session: Self.session).selections.first)
        #expect(info.length == text.utf16.count)
        #expect(info.text.utf16.count == EditorSelectionInfo.maxTextUnits && info.truncated == true)
        try await rig.close(hold)
    }

    @Test func atMostMaxSelections() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abc")
        var holds: [EditorHold] = []
        for _ in 0 ... EditorSelections.maxSelections {
            let hold = try await rig.open(file)
            try await Self.select(rig, hold, revision: 0, 1)
            holds.append(hold)
        }
        #expect(await rig.editors.selections(session: Self.session).selections.count == EditorSelections.maxSelections)
        for hold in holds { try await rig.close(hold) }
    }

    @Test func refusals() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let file = try rig.write("a.txt", "abc")
        let hold = try await rig.open(file)
        let buffer = try #require(hold.opened.buffer)
        let holder = try #require(hold.holder)
        func select(epoch: String = buffer.epoch, bufferID: String = buffer.bufferID, revision: Int = 0, holder: UInt64 = holder) async -> ProtocolError.Code? {
            await Self.code {
                try await rig.editors.select(
                    EditorSelectParams(sessionID: Self.session, bufferID: bufferID, epoch: epoch, revision: revision, location: 0, length: 0),
                    holder: holder
                )
            }
        }
        #expect(await select(epoch: "old") == .notFound)
        #expect(await select(bufferID: "nope") == .notFound)
        #expect(await select(holder: holder + 99) == .notFound)
        #expect(await select(revision: 1) == .invalidRequest)
        // A base older than the kept history: reopen.
        for revision in 0 ... EditorBuffers.maxHistory {
            _ = try await rig.edit(hold, base: revision, [TextOp(offset: 0, length: 0, text: "x")])
        }
        #expect(await select(revision: 0) == .notFound)
        #expect(await select(revision: EditorBuffers.maxHistory + 1) == nil)
        try await rig.close(hold)
    }
}
