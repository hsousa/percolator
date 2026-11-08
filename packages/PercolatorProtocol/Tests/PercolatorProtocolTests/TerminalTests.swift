import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct TerminalTests {
    static let host = HostID(rawValue: "studio")
    static let date = Date(timeIntervalSince1970: 1_792_000_000)
    static let terminalID = TerminalID(host: host, local: "t1")
    static let sessionID = SessionID(host: host, local: "s1")

    static let info = TerminalInfo(
        id: terminalID, name: "zsh", command: nil, cwd: "/w", state: .exited, exitCode: 0, signal: nil, createdAt: date
    )

    func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    @Test func modelsRoundTrip() throws {
        #expect(try roundTrip(Self.info) == Self.info)
        let open = TerminalOpenParams(sessionID: Self.sessionID, preset: "dev", cols: 80, rows: 24)
        #expect(try roundTrip(open) == open)
        let target = TerminalTarget(terminalID: Self.terminalID)
        #expect(try roundTrip(target) == target)
        let resize = TerminalResizeParams(terminalID: Self.terminalID, cols: 120, rows: 40)
        #expect(try roundTrip(resize) == resize)
        let subscribe = TerminalSubscribeParams(terminalID: Self.terminalID, streamID: 5)
        #expect(try roundTrip(subscribe) == subscribe)
        let subscription = TerminalSubscription(terminalID: Self.terminalID, streamID: 5, replayStart: 10, replayEnd: 99, cols: 80, rows: 24, info: Self.info)
        #expect(try roundTrip(subscription) == subscription)
        let notice = TerminalNotice(terminalID: Self.terminalID, streamID: 5, kind: .overflow)
        #expect(try roundTrip(notice) == notice)
    }

    @Test func infoDefaults() {
        let info = TerminalInfo(id: Self.terminalID, name: "n", command: "ls", cwd: "/", createdAt: Self.date)
        #expect(info.state == .running)
        #expect(info.exitCode == nil)
        #expect(info.signal == nil)
    }

    @Test func unknownEnumValuesFallBack() throws {
        let decoder = PercolatorJSON.decoder()
        #expect(try decoder.decode(TerminalState.self, from: Data(#""zombie""#.utf8)) == .exited)
        #expect(try decoder.decode(TerminalNoticeKind.self, from: Data(#""meltdown""#.utf8)) == .closed)
        #expect(try decoder.decode(TerminalState.self, from: Data(#""running""#.utf8)) == .running)
        #expect(try decoder.decode(TerminalNoticeKind.self, from: Data(#""inputDropped""#.utf8)) == .inputDropped)
    }

    @Test func dataFrameHeaderIsPinned() {
        let data = TerminalData(streamID: 1, offset: 0x0102_0304_0506_0708, bytes: Data([0xAA, 0xBB]))
        let frame = data.frame()
        #expect(frame.kind == .data)
        #expect(Array(frame.payload.prefix(12)) == [0, 0, 0, 1, 1, 2, 3, 4, 5, 6, 7, 8])
        #expect(Array(frame.payload.dropFirst(12)) == [0xAA, 0xBB])
    }

    @Test func dataFrameRoundTrips() {
        let data = TerminalData(streamID: 0xDEAD_BEEF, offset: UInt64.max - 1, bytes: Data("hello\u{1b}[0m".utf8))
        #expect(TerminalData(frame: data.frame()) == data)
    }

    @Test func emptyBytesAreAllowed() {
        let data = TerminalData(streamID: 7, offset: 3, bytes: Data())
        #expect(data.frame().payload.count == TerminalData.headerLength)
        #expect(TerminalData(frame: data.frame()) == data)
    }

    @Test func malformedFramesAreRejected() {
        #expect(TerminalData(frame: Frame(kind: .control, payload: Data(repeating: 0, count: 20))) == nil)
        #expect(TerminalData(frame: Frame(kind: .data, payload: Data(repeating: 0, count: 11))) == nil)
    }

    @Test func parsedBytesHaveZeroBasedIndices() {
        // Frame payloads may be slices; parsing must not depend on startIndex being 0.
        let whole = TerminalData(streamID: 2, offset: 9, bytes: Data([1, 2, 3])).frame().payload
        let padded = Data([0xFF, 0xFF]) + whole
        let sliced = padded.dropFirst(2)
        #expect(TerminalData(frame: Frame(kind: .data, payload: sliced)) == TerminalData(streamID: 2, offset: 9, bytes: Data([1, 2, 3])))
    }
}
