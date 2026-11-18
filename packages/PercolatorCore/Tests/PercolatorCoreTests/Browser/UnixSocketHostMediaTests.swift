import Darwin
import Foundation
import Synchronization
import Testing

@testable import PercolatorCore

/// The daemon end of the host media connection (#317) on a real socket: the test's listener stands in for the host,
/// answers the launch (first connection), then the media connection (auth with the same token, then `media`).
extension UnixSocketHostLauncherTests {
    static let mediaReady = #"{"id":2,"ok":true,"result":{"media":"ready"}}"#

    /// How the test's end answers the `media` line.
    enum MediaAnswer: Sendable {
        /// `reply` + "\n" + `extra` in one write.
        case reply(String, extra: Data = Data())
        case close
        case silent
    }

    struct BadMediaLine: Error, CustomStringConvertible {
        var description: String
    }

    /// Accepts the media connection on `host.listener`, checks its auth (same token as fd 3) and its `media` line, answers.
    static func answerMedia(_ host: Host, rig: Rig, auth: AuthAnswer = .accept(), _ answer: MediaAnswer) async throws -> TestPeer {
        let peer = try #require(await host.listener.accept(), "no media connection")
        do {
            try await answerAuth(peer, rig: rig, auth)
            if case .accept = auth {} else { return peer }
            let line = try #require(await peer.readLine(), "no media line")
            let json = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], Comment(rawValue: line))
            guard json.count == 3, json["id"] as? Int == 2, json["op"] as? String == "media",
                  (json["args"] as? [String: String]) == [:] else { throw BadMediaLine(description: line) }
            switch answer {
            case let .reply(reply, extra): peer.send(Data((reply + "\n").utf8) + extra)
            case .close: peer.close()
            case .silent: break
            }
            return peer
        } catch {
            peer.close()
            throw error
        }
    }

    /// Opens the media channel against `answer`; the peer is closed by the caller. Without a `timeout` the deadline is on
    /// a frozen clock (`TestNow`): it never passes, so only `answer` decides, however long a loaded machine takes (#424).
    /// A `timeout` is real time, for the tests of the deadline itself.
    static func openMedia(
        _ host: Host, rig: Rig, timeout: Duration? = nil, auth: AuthAnswer = .accept(), _ answer: MediaAnswer = .reply(mediaReady)
    ) async throws -> (any BrowserHostMediaConnection, TestPeer) {
        let opening = Task {
            if let timeout { return try await host.connection.openMedia(timeout: timeout) }
            return try await host.connection.openMedia(timeout: .seconds(5), now: TestNow().now)
        }
        let peer: TestPeer
        do {
            peer = try await answerMedia(host, rig: rig, auth: auth, answer)
        } catch {
            opening.cancel()
            _ = try? await opening.value
            throw error
        }
        do {
            return (try await opening.value, peer)
        } catch {
            peer.close()
            throw error
        }
    }

    /// Every record until `records` ends, or nil (recorded as an issue) when it hasn't ended within `timeout`.
    static func recordsUntilEnd(of records: AsyncStream<HostMediaRecord>, within timeout: Duration = TestTiming.prompt) async -> [HostMediaRecord]? {
        let all = await withTaskGroup(of: [HostMediaRecord]?.self) { group in
            group.addTask {
                var all: [HostMediaRecord] = []
                for await record in records { all.append(record) }
                return all
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        if all == nil { Issue.record("records did not end within \(timeout)") }
        return all
    }

    /// EOF on `peer` within the prompt timeout (the daemon closed its end).
    static func seesEOF(_ peer: TestPeer) async -> Bool {
        await peer.readLine() == nil
    }

    static func frame(_ sid: String, flags: UInt8 = HostMediaRecord.keyframe, bytes: Int = 16) -> HostMediaRecord {
        HostMediaRecord(sid: sid, flags: flags, ptsUs: 33, width: 1280, height: 720, ltr: 0, crop: nil,
                        payload: Data(repeating: 0x5A, count: bytes))
    }

    static func expectRefused(_ expected: BrowserHostError? = nil, _ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("expected the media channel to be refused")
        } catch let error as BrowserHostError {
            if let expected { #expect(error == expected) } else if case .unavailable = error {} else { Issue.record("got \(error)") }
        } catch {
            Issue.record("expected BrowserHostError, got \(error)")
        }
    }

    // MARK: - Handshake

    @Test func theMediaChannelAuthenticatesWithTheLaunchTokenThenYieldsRecordsAndTakesControls() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let record = Self.frame("m1")
            let (media, peer) = try await Self.openMedia(host, rig: rig, .reply(Self.mediaReady, extra: HostMediaCodec.encode(record)))
            defer { peer.close() }
            var iterator = media.records.makeAsyncIterator()
            #expect(await iterator.next() == record)
            try await media.send(.keyframe(sid: "m1"))
            #expect(await peer.readLine() == #"{"args":{"sid":"m1"},"id":1,"op":"keyframe"}"#)
            try await media.send(.stop(sid: "m1"))
            #expect(await peer.readLine() == #"{"args":{"sid":"m1"},"id":2,"op":"stop"}"#)
            // A record split over writes, then the host closes: the stream ends after it.
            let next = HostMediaCodec.encode(Self.frame("m2", flags: 0))
            peer.send(next.prefix(9))
            try await Task.sleep(for: .milliseconds(20))
            peer.send(next.dropFirst(9))
            #expect(await iterator.next()?.sid == "m2")
            peer.close()
            #expect(await iterator.next() == nil)
            // The control connection is untouched.
            try await host.connection.write(Data("{\"id\":9}\n".utf8))
            #expect(await host.peer.readLine() == "{\"id\":9}")
        }
    }

    @Test func recordsSentLaterAndManyInOneWriteArriveInOrder() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            let frames = (0 ..< 20).map { Self.frame("s\($0)", flags: 0, bytes: 100 + $0) }
            peer.send(frames.map(HostMediaCodec.encode).reduce(Data(), +))
            peer.close()
            #expect(await Self.recordsUntilEnd(of: media.records) == frames)
        }
    }

    @Test func aRefusedMediaReplyThrows() async throws {
        let rows = [
            #"{"id":2,"ok":false,"code":"invalidRequest"}"#,
            #"{"id":3,"ok":true,"result":{"media":"ready"}}"#,
            #"{"id":2,"ok":true}"#,
            #"{"id":2,"ok":true,"result":{"media":"busy"}}"#,
            #"{"event":"ready","data":{}}"#,
            "not json",
        ]
        for row in rows {
            let rig = try Rig()
            try await Self.withHost(rig) { host in
                await Self.expectRefused(.unavailable("host refused the media channel")) {
                    let (media, peer) = try await Self.openMedia(host, rig: rig, .reply(row))
                    peer.close()
                    await media.close()
                }
            }
        }
    }

    @Test func aMediaConnectionThatFailsAuthOrHangsUpThrows() async throws {
        for auth in [AuthAnswer.close, .reply(#"{"id":1,"ok":false}"#)] {
            let rig = try Rig()
            try await Self.withHost(rig) { host in
                await Self.expectRefused(.unavailable("host rejected authentication")) {
                    let (media, peer) = try await Self.openMedia(host, rig: rig, auth: auth)
                    peer.close()
                    await media.close()
                }
            }
        }
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            await Self.expectRefused(.unavailable("host refused the media channel")) {
                let (media, peer) = try await Self.openMedia(host, rig: rig, .close)
                peer.close()
                await media.close()
            }
        }
    }

    /// #483: the socket was taken over after launch (same-uid squatter): the media connection fails the launch's peer
    /// check and is closed before the token goes out.
    @Test func aMediaPeerThatFailsTheHostCheckNeverGetsTheToken() async throws {
        let rig = try Rig()
        let vetted = Atomic<Int>(0)
        // The launch connection passes, every later one fails.
        let check = HostPeerCheck { _ in { _ in vetted.add(1, ordering: .relaxed).newValue == 1 } }
        try await Self.withHost(rig, launcher: rig.launcher(peerCheck: check)) { host in
            let opening = Task { try await host.connection.openMedia(timeout: .seconds(5), now: TestNow().now) }
            let peer = try #require(await host.listener.accept(), "no media connection")
            defer { peer.close() }
            await Self.expectRefused(HostPeerCheck.notTheHost) { _ = try await opening.value }
            #expect(await peer.readLineResult() == .endOfFile, "closed without a byte")
            #expect(vetted.load(ordering: .relaxed) == 2)
        }
    }

    @Test func noMediaReplyWithinTheDeadlineThrows() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            await Self.expectRefused {
                let (media, peer) = try await Self.openMedia(host, rig: rig, timeout: .milliseconds(400), .silent)
                peer.close()
                await media.close()
            }
            // No upper bound (#461): `openMedia` is cancellable, so a deadline that never fires fails at the time limit.
        }
        let silentAuth = try Rig()
        try await Self.withHost(silentAuth) { host in
            await Self.expectRefused {
                let (media, peer) = try await Self.openMedia(host, rig: silentAuth, timeout: .milliseconds(400), auth: .silent)
                peer.close()
                await media.close()
            }
        }
    }

    /// The deadline is timed by `now` alone (#424): on a frozen clock a silent host is refused only once the clock jumps
    /// past it, never by how long a loaded machine took.
    @Test func theMediaDeadlineIsTimedByTheInjectedClock() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let clock = TestNow()
            let opening = Task { try await host.connection.openMedia(timeout: .seconds(5), now: clock.now) }
            defer { opening.cancel() }
            let peer = try await Self.answerMedia(host, rig: rig, .silent)
            defer { peer.close() }
            clock.jump(.seconds(3600))
            await Self.expectRefused(.unavailable("host refused the media channel")) { _ = try await opening.value }
        }
    }

    @Test func nothingListeningFailsAfterTheConnectDeadline() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            host.listener.close()  // socket file gone: every connect attempt fails
            // Timed by the injected clock (#775): the connect is retried until the clock jumps past the deadline.
            let clock = TestNow()
            let connection = host.connection
            let opening = Task { try await connection.openMedia(timeout: .seconds(5), now: clock.now) }
            defer { opening.cancel() }
            // Three reads: the deadline is on the clock, and two failed connects found it not passed: it retries
            // (giving up at the first failure takes two reads only).
            #expect(await Self.eventually { clock.reads >= 3 })
            clock.jump(.seconds(5))
            await Self.expectRefused(.unavailable("media connect timed out")) {
                _ = try await withTaskCancellationHandler { try await opening.value } onCancel: { opening.cancel() }
            }
        }
    }

    @Test func cancellingTheOpenEndsItAndClosesTheSocket() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let opening = Task { try await host.connection.openMedia(timeout: .seconds(30)) }
            let peer = try await Self.answerMedia(host, rig: rig, .silent)
            defer { peer.close() }
            opening.cancel()
            await #expect(throws: CancellationError.self) { _ = try await opening.value }
            #expect(await Self.seesEOF(peer))
        }
    }

    @Test func aConnectionWithoutAMediaChannelRefuses() async throws {
        await Self.expectRefused(.unavailable("no media channel")) { _ = try await NoMediaConnection().openMedia() }
    }

    @Test func eachOpenIsAFreshConnection() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (first, firstPeer) = try await Self.openMedia(host, rig: rig)
            defer { firstPeer.close() }
            firstPeer.send(HostMediaCodec.encode(Self.frame("a")))
            var one = first.records.makeAsyncIterator()
            #expect(await one.next()?.sid == "a")
            let (second, secondPeer) = try await Self.openMedia(host, rig: rig)
            defer { secondPeer.close() }
            secondPeer.send(HostMediaCodec.encode(Self.frame("b")))
            var two = second.records.makeAsyncIterator()
            #expect(await two.next()?.sid == "b")
            // The newer connection replaced the first: it ends, the second goes on.
            #expect(await one.next() == nil)
            try await second.send(.hold(sid: "b", on: true))
            #expect(await secondPeer.readLine()?.contains(#""op":"hold""#) == true)
        }
    }

    // MARK: - Hostile records, host loss

    @Test func anOversizeLengthEndsTheStreamAndClosesTheConnection() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            let good = Self.frame("ok")
            let length = UInt32(HostMediaCodec.maxRecord - 4 + 1)
            peer.send(HostMediaCodec.encode(good) + Data([UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]))
            #expect(await Self.recordsUntilEnd(of: media.records) == [good])
            #expect(await Self.seesEOF(peer))
            await #expect(throws: BrowserHostError.self) { try await media.send(.keyframe(sid: "ok")) }
        }
    }

    @Test func aMalformedRecordEndsTheStream() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            var bad = HostMediaCodec.encode(Self.frame("ab"))
            bad[5] = 0x2F  // "/" in the sid
            peer.send(bad + HostMediaCodec.encode(Self.frame("never")))
            #expect(await Self.recordsUntilEnd(of: media.records) == [])
            #expect(await Self.seesEOF(peer))
        }
    }

    @Test func theHostDyingMidRecordEndsTheStreamWithoutAHalfRecord() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            let first = Self.frame("a")
            peer.send(HostMediaCodec.encode(first) + HostMediaCodec.encode(Self.frame("b", bytes: 4000)).prefix(100))
            peer.close()
            #expect(await Self.recordsUntilEnd(of: media.records) == [first])
        }
    }

    @Test func theHostProcessExitingEndsTheStream() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }  // the test's end stays open: only the process exit can end the stream
            let pid = try #require(await rig.pid())
            kill(pid, SIGKILL)
            #expect(await Self.recordsUntilEnd(of: media.records) == [])
        }
    }

    @Test func manySequentialOpensLeaveNoExtraExitWaiters() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            var peers: [TestPeer] = []
            defer { peers.forEach { $0.close() } }
            var last: (any BrowserHostMediaConnection)?
            for _ in 0 ..< 8 {
                let (media, peer) = try await Self.openMedia(host, rig: rig)
                peers.append(peer)
                last = media
            }
            #expect(host.connection.waiterCountForTesting <= 1, "at most the host's one exit watcher, none per media connection")
            let pid = try #require(await rig.pid())
            kill(pid, SIGKILL)
            // Host exit still ends the current media stream.
            #expect(await Self.recordsUntilEnd(of: try #require(last).records) == [])
        }
    }

    @Test func openMediaFailsFastOnceTheHostProcessHasExited() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let pid = try #require(await rig.pid())
            kill(pid, SIGKILL)
            await untilCancelled { [connection = host.connection] in await connection.logFlushed() }
            await Self.expectRefused(.unavailable("host exited")) { _ = try await host.connection.openMedia(timeout: .seconds(5)) }
        }
    }

    @Test func aReaderThatFallsBehindPastTheBufferEndsTheConnection() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            let count = UnixSocketMediaConnection.recordBuffer + 6
            let frames = (0 ..< count).map { Self.frame("f\($0)", flags: 0, bytes: 8) }
            peer.sendInBackground(frames.map(HostMediaCodec.encode).reduce(Data(), +))
            // Nobody reads: the reader thread fills the stream's buffer, then gives up on the connection.
            #expect(await Self.seesEOF(peer))
            let received = await Self.recordsUntilEnd(of: media.records)
            #expect(received == Array(frames.prefix(UnixSocketMediaConnection.recordBuffer)), "oldest kept, in order")
        }
    }

    // MARK: - Controls, close

    @Test func concurrentControlsArriveAsWholeLines() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            let tokens = (1 ... 64).map { UInt64($0) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0 ..< 40 {
                    group.addTask { try await media.send(.ltr(sid: "s\(index)", tokens: tokens)) }
                }
                try await group.waitForAll()
            }
            var sids: Set<String> = []
            var ids: Set<Int> = []
            for _ in 0 ..< 40 {
                let line = try #require(await peer.readLine())
                let request = try JSONDecoder().decode(BrowserHostRequest.self, from: Data(line.utf8))
                #expect(request.op == "ltr" && request.args["tokens"]?.split(separator: ",").count == 64)
                sids.insert(request.args["sid"] ?? "")
                ids.insert(request.id)
            }
            #expect(sids.count == 40 && ids == Set(1 ... 40))
        }
    }

    @Test func anInvalidControlIsRefusedAndNothingIsWritten() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            for bad in [HostMediaControl.keyframe(sid: "a\nb"), .stop(sid: ""), .ltr(sid: "s", tokens: []),
                        .encode(tab: "", sid: "s", bitrate: 1, fps: 1, maxPixels: 1)] {
                await #expect(throws: BrowserHostError.host(code: "invalidRequest", message: "bad media control")) { try await media.send(bad) }
            }
            // Outside the host's ranges: the host would drop these silently.
            for bad in [HostMediaControl.rate(sid: "s", bitrate: 99_999, fps: 30), .rate(sid: "s", bitrate: 1_000_000, fps: 61),
                        .encode(tab: "t", sid: "s", bitrate: 1_000_000, fps: 30, maxPixels: 100)] {
                await #expect(throws: BrowserHostError.host(code: "invalidRequest", message: "bad media control")) { try await media.send(bad) }
            }
            try await media.send(.refresh(sid: "ok"))
            #expect(await peer.readLine() == #"{"args":{"sid":"ok"},"id":1,"op":"refresh"}"#, "the first line written; ids not spent on refusals")
        }
    }

    @Test func closeEndsRecordsAndLaterSendsThrow() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            await media.close()
            #expect(await Self.recordsUntilEnd(of: media.records) == [])
            #expect(await Self.seesEOF(peer))
            await #expect(throws: BrowserHostError.self) { try await media.send(.keyframe(sid: "a")) }
            await media.close()  // idempotent
        }
    }

    @Test func abandoningTheRecordsStreamClosesTheConnection() async throws {
        let rig = try Rig()
        try await Self.withHost(rig) { host in
            let (media, peer) = try await Self.openMedia(host, rig: rig)
            defer { peer.close() }
            let reading = Task {
                for await _ in media.records {}
            }
            try await Task.sleep(for: .milliseconds(20))
            reading.cancel()
            await reading.value
            #expect(await Self.seesEOF(peer))
        }
    }
}

/// A connection with no media channel: the protocol's default `openMedia()`.
private struct NoMediaConnection: BrowserHostConnection {
    var incoming: AsyncStream<Data> { AsyncStream { $0.finish() } }
    func write(_ line: Data) async throws {}
    func terminate(killAfter: Duration) async {}
}
