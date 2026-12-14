import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Attach snapshots from the hub's mirror (ADR 0049, #1386), below the supervisor: what a 198+ client is painted from.
@Suite(.timeLimit(.minutes(1))) struct TerminalSnapshotTests {
    static let esc = "\u{1B}"
    static let id = TerminalID(host: HostID(rawValue: "h"), local: "t")

    /// The screen a fresh mirror of the same size shows after `bytes` (a client painting the snapshot).
    static func painted(_ bytes: [UInt8], columns: UInt16, rows: UInt16) async throws -> String {
        let viewer = try TerminalMirror(columns: columns, rows: rows, theme: .default)
        viewer.feed(Data(bytes), answering: false)
        return await viewer.screen()
    }

    @Test func aSnapshotRecreatesTheScreen() async throws {
        let e = Self.esc
        let mirror = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        mirror.feed(TerminalMirrorFixtures.bytes.prefix(200) + Data("\(e)[1;31mred\(e)[0m a界b👍\r\n$ ".utf8), answering: false)
        let bytes = await mirror.enqueueSnapshot().value() ?? []
        #expect(!bytes.isEmpty)
        #expect(try await Self.painted(bytes, columns: 40, rows: 10) == mirror.screen())
    }

    /// The history it carries is capped (the mirror keeps more).
    @Test func historyIsCapped() async throws {
        let mirror = try TerminalMirror(columns: 20, rows: 4, theme: .default)
        let lines = TerminalMirror.snapshotHistoryRows + 100
        mirror.feed(Data((0 ..< lines).map { "L\($0)" }.joined(separator: "\r\n").utf8), answering: false)
        let text = String(decoding: await mirror.enqueueSnapshot().value() ?? [], as: UTF8.self)
        #expect(text.contains("L\(lines - 1)"))
        #expect(text.contains("L\(lines - 4 - TerminalMirror.snapshotHistoryRows)\r\n"))
        #expect(!text.contains("L\(lines - 5 - TerminalMirror.snapshotHistoryRows)\r\n"), "older than the cap")
    }

    /// A program that entered the alternate screen more than the 2 MiB ring ago reattaches correctly: the ring has lost
    /// the switch and the primary screen; the snapshot has both.
    @Test func anAlternateScreenEnteredLongAgoReattaches() async throws {
        let e = Self.esc
        let hub = TerminalOutputHub()
        let mirror = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        hub.open(Self.id, mirror: mirror)
        hub.append(Data("$ ls\r\nprimary line\r\n$ vim\r\n\(e)[?10".utf8), to: Self.id, own: true)
        hub.append(Data("49h\(e)[?1h\(e)[H\(e)[2J".utf8), to: Self.id, own: true)
        let frame = Data(((0 ..< 9).map { "\(e)[\($0 + 1);1H~ redraw" }.joined() + "\(e)[10;1Hstatus").utf8)
        var written = 0
        while written <= 2 * TerminalOutputHub.defaultScrollbackCapacity {
            hub.append(frame, to: Self.id, own: true)
            written += frame.count
        }
        let old = try #require(hub.subscribe(Self.id, answersQueries: true))
        #expect(!String(decoding: old.replay, as: UTF8.self).contains("primary line"), "the byte replay lost it")
        #expect(old.snapshot == nil)

        let new = try #require(hub.subscribe(Self.id, answersQueries: false))
        let ticket = try #require(new.snapshot)
        #expect(new.replay.isEmpty)
        let bytes = await ticket.value() ?? []
        #expect(try await Self.painted(bytes, columns: 40, rows: 10) == mirror.screen())
        #expect(await mirror.screen().contains("status"))

        // Leaving the alternate screen brings back the primary on both.
        let leave = Data("\(e)[?1049l".utf8)
        let viewer = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        viewer.feed(Data(bytes) + leave, answering: false)
        hub.append(leave, to: Self.id, own: true)
        #expect(await mirror.screen().contains("primary line"))
        #expect(await viewer.screen() == mirror.screen())
    }

    /// Back on the primary screen, the cached one is dropped: the snapshot is of the live primary.
    @Test func leavingTheAlternateScreenSnapshotsTheLivePrimary() async throws {
        let e = Self.esc
        let mirror = try TerminalMirror(columns: 30, rows: 6, theme: .default)
        mirror.feed(Data("before\r\n\(e)[?1049hvim\(e)[?1049lafter".utf8), answering: false)
        let text = String(decoding: await mirror.enqueueSnapshot().value() ?? [], as: UTF8.self)
        #expect(text.contains("after"))
        #expect(!text.contains("vim"))
        #expect(!text.contains("\(e)[?1049h"))
    }

    /// The snapshot is taken at exactly the subscriber's start: bytes appended right after go to the subscriber, never
    /// into the snapshot, and nothing between is lost.
    @Test func theSnapshotMatchesTheSubscribersStart() async throws {
        let hub = TerminalOutputHub()
        let mirror = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        hub.open(Self.id, mirror: mirror)
        hub.append(Data("one\r\n".utf8), to: Self.id, own: true)
        let attached = try #require(hub.subscribe(Self.id, answersQueries: false))
        hub.append(Data("two\r\n".utf8), to: Self.id, own: true)
        let snapshot = String(decoding: await attached.snapshot?.value() ?? [], as: UTF8.self)
        #expect(snapshot.contains("one"))
        #expect(!snapshot.contains("two"))
        #expect(attached.replayEnd == 5)
        let first = Mutex<TerminalDelivery?>(nil)
        let drain = Task {
            await attached.subscriber.drain { delivery in first.withLock { $0 = $0 ?? delivery } }
        }
        #expect(await TerminalProbe.eventually { first.withLock { $0 } != nil })
        #expect(first.withLock { $0 } == .bytes(start: 5, Data("two\r\n".utf8)))
        hub.unsubscribe(attached.subscriber, from: Self.id)
        await drain.value
    }

    /// Without a mirror (libghostty refused one) a new client gets the bytes and answers its queries itself.
    @Test func noMirrorFallsBackToTheByteReplay() throws {
        let hub = TerminalOutputHub()
        hub.open(Self.id)
        hub.append(Data("text".utf8), to: Self.id, own: true)
        let attached = try #require(hub.subscribe(Self.id, answersQueries: false))
        #expect(attached.snapshot == nil)
        #expect(attached.replay == Data("text".utf8))
        #expect(hub.answeringCount(Self.id) == 1)
    }

    @Test func answeringCountsOnlyOlderClients() throws {
        let hub = TerminalOutputHub()
        let mirror = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        hub.open(Self.id, mirror: mirror)
        let new = try #require(hub.subscribe(Self.id, answersQueries: false))
        #expect(hub.answeringCount(Self.id) == 0)
        #expect(hub.subscriberCount(Self.id) == 1)
        let old = try #require(hub.subscribe(Self.id, answersQueries: true))
        #expect(hub.answeringCount(Self.id) == 1)
        hub.unsubscribe(old.subscriber, from: Self.id)
        #expect(hub.answeringCount(Self.id) == 0)
        hub.finish(Self.id, .exited)
        #expect(hub.answeringCount(Self.id) == 0)
        hub.unsubscribe(new.subscriber, from: Self.id)
        hub.remove(Self.id)
        #expect(hub.answeringCount(Self.id) == 0)
    }

    /// Bytes appended to an ended channel reach neither the ring nor the mirror (the snapshot matches the replay).
    @Test func anEndedChannelFeedsNothing() async throws {
        let hub = TerminalOutputHub()
        let mirror = try TerminalMirror(columns: 40, rows: 10, theme: .default)
        hub.open(Self.id, mirror: mirror)
        hub.append(Data("kept".utf8), to: Self.id)
        hub.finish(Self.id, .exited)
        hub.append(Data("lost".utf8), to: Self.id)
        await mirror.drained()
        #expect(await mirror.screen() == "kept")
    }

    /// A snapshot past the byte cap drops its oldest history rows (a client's unread-output limit would end every attach);
    /// the screen and the newest history stay.
    @Test func aSnapshotStaysUnderItsByteCap() async throws {
        let e = Self.esc
        let limit = 4096
        let mirror = try TerminalMirror(columns: 40, rows: 4, theme: .default, maxSnapshotBytes: limit)
        let lines = (0 ..< 500).map { "\(e)[38;2;\($0 % 256);1;2mrow \($0)\(e)[0m" }.joined(separator: "\r\n")
        mirror.feed(Data(lines.utf8), answering: false)
        let bytes = await mirror.enqueueSnapshot().value() ?? []
        #expect(bytes.count <= limit)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(text.contains("row 499") && text.contains("row 490"))
        let painted = try await Self.painted(bytes, columns: 40, rows: 4)
        #expect(painted.hasPrefix("row 3") && painted.hasSuffix("row 498\nrow 499"))
        #expect(await mirror.screen().hasSuffix(painted), "the newest history and the screen, as the mirror has them")
    }

    /// A cancelled wait for a snapshot ends with nil, whether it was waiting already or not yet.
    @Test func aSnapshotWaitObservesCancellation() async {
        let ticket = TerminalSnapshotTicket()
        let waiting = Task { await ticket.value() }
        let cancelledFirst = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ticket.value()
        }
        waiting.cancel()
        #expect(await waiting.value == nil)
        #expect(await cancelledFirst.value == nil)
        ticket.fulfil([1])
        #expect(await ticket.value() == [1])
    }
}
