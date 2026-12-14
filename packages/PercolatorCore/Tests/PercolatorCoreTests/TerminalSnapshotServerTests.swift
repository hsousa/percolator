import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `terminal.subscribe` by protocol version (#1386): 198+ peers get the mirror's VT snapshot in stream-local offsets,
/// older ones the byte replay.
@Suite(.timeLimit(.minutes(2))) struct TerminalSnapshotServerTests {
    static let olderPeer = ProtocolVersion.terminalSnapshot - 1

    /// Every frame of `stream` contiguous from `start`.
    static func contiguous(_ frames: [TerminalData], from start: UInt64) -> Bool {
        var expected = start
        for frame in frames {
            guard frame.offset == expected else { return false }
            expected += UInt64(frame.bytes.count)
        }
        return true
    }

    @Test func aNewPeerGetsTheSnapshotThenLiveBytesAfterIt() async throws {
        try await TerminalRig.with { rig in
            let id = rig.terminal.id
            let writer = try await RawClient.connect(rig.socket, protocolVersion: Self.olderPeer)
            _ = try await writer.subscribe(id, stream: 1)
            await writer.waitUntilReady(stream: 1)
            try await writer.input("spew 3000\necho BEFORE\n", stream: 1)
            _ = await writer.collect(stream: 1, until: "BEFORE")

            let client = try await RawClient.connect(rig.socket)
            let subscription = try await client.subscribe(id, stream: 5)
            #expect(subscription.snapshot == true)
            #expect(subscription.replayStart == 0)
            #expect(subscription.replayEnd > 0)
            try await client.input("echo AFTER\n", stream: 5)
            let seen = await client.collect(stream: 5, until: "AFTER")
            #expect(Self.contiguous(seen.frames, from: 0), "snapshot then live, no gap or overlap")
            #expect(seen.frames.contains { $0.offset == subscription.replayEnd }, "live starts at the snapshot's end")
            let snapshot = seen.frames.filter { $0.offset < subscription.replayEnd }.reduce(Data()) { $0 + $1.bytes }
            #expect(UInt64(snapshot.count) == subscription.replayEnd)
            #expect(String(decoding: snapshot, as: UTF8.self).contains("BEFORE"))
            writer.close()
            client.close()
        }
    }

    @Test func anOlderPeerStillGetsTheByteReplay() async throws {
        try await TerminalRig.with { rig in
            let id = rig.terminal.id
            let client = try await RawClient.connect(rig.socket, protocolVersion: Self.olderPeer)
            _ = try await client.subscribe(id, stream: 1)
            await client.waitUntilReady(stream: 1)
            try await client.input("echo MARK\n", stream: 1)
            _ = await client.collect(stream: 1, until: "MARK")

            let again = try await RawClient.connect(rig.socket, protocolVersion: Self.olderPeer)
            let subscription = try await again.subscribe(id, stream: 2)
            #expect(subscription.snapshot == nil)
            let end = rig.f.terminals.hub.endOffset(id) ?? 0
            #expect(subscription.replayEnd == end)
            let replay = await again.collect(stream: 2, until: "MARK")
            #expect(Self.contiguous(replay.frames, from: subscription.replayStart))
            #expect(replay.text.contains("READY"), "the program's own bytes")
            #expect(rig.f.terminals.hub.answeringCount(id) == 2)
            client.close()
            again.close()
        }
    }
}
