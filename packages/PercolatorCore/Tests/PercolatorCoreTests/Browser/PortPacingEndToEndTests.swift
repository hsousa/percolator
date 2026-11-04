import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The frame-count exposure (#259): `FramedConnection` drops the whole connection past 1024 unread frames, while port
/// windows count bytes. A target writing 1 byte at a time while the client's read loop stalls must not overflow it.
@Suite(.timeLimit(.minutes(1))) struct PortPacingEndToEndTests {
    @Test func aOneByteTrickleSurvivesAStalledClientReadLoop() async throws {
        let f = try await TunnelFixture.start()
        let gated = ReadGatedTransport(try await FramedConnection.connect(unixPath: f.temp.url.appending(path: "d.sock").path))
        let (client, _) = try await DaemonClient.connect(transport: gated, clientKind: .test)
        let count = 20_000
        let target = try TrickleTarget(count: count)
        let stream = try await client.openPort(target.port)
        try await Task.sleep(for: .milliseconds(30))
        gated.hold()
        let framesBefore = gated.dataFrames
        try await Task.sleep(for: .milliseconds(300))
        let writtenWhileHeld = target.bytesWritten
        gated.release()
        var all = Data()
        await withDeadline("the trickled bytes") {
            for await chunk in stream {
                all.append(chunk)
                if all.count >= count { break }
            }
        } unpark: {
            await stream.close()
        }
        let frames = gated.dataFrames
        // The numbers behind the bound, in the test log.
        print("PortPacing: data frames \(frames) (\(framesBefore) before the hold), bytes written by the end of the hold \(writtenWhileHeld)")
        #expect(gated.failure == nil, "the host connection dropped: \(gated.failure ?? "")")
        #expect(all == TrickleTarget.expected(count))
        // The connection still answers after the stall: a request to a closed port is refused by the daemon, not lost.
        let closedPort = try await freePort()
        do {
            _ = try await client.openPort(closedPort)
            Issue.record("expected portRefused")
        } catch let error as ProtocolError {
            #expect(error.code == .portRefused)
        }
        await stream.close()
        await client.close()
        await f.finish()
    }
}
