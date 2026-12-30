import Darwin
import Foundation
import PercolatorProtocol
import Synchronization
import Testing

@testable import PercolatorCore

// Opt-in real host (#317), part of `RealBrowserHostTests` (same env flag, `.serialized`, harness): the daemon's
// `BrowserService` + `BrowserMedia` (`ServiceMediaHost`) against the real host, viewers = in-process lanes
// (`MediaViewer`: frames recorded at receipt, acked at once unless told otherwise). #12 attach/frames/budgets/resize/
// keyframe/detach, #13 slow + stalled consumers, #14 host SIGKILL + relaunch and remote input, #15 measurements
// (printed `MEASURED media …` lines, recorded in helpers/browser-host/AGENTS.md).
extension RealBrowserHostTests {
    static let mediaHost = HostID(rawValue: "t")

    /// One viewer connection's lane.
    final class MediaViewer: Sendable {
        enum Item: Sendable {
            case config(width: Int, height: Int, codec: SimulatorCodec)
            case frame(seq: UInt32, keyframe: Bool, refresh: Bool, ptsUs: UInt64, bytes: Int)
        }

        struct Received: Sendable {
            let item: Item
            let receiptUs: UInt64
        }

        private struct State {
            var received: [Received] = []
            var ended: [BrowserMediaEnded] = []
            var acking = true
            var unacked: [UInt32] = []
            var gated = false
            var parked: [CheckedContinuation<Void, Never>] = []
            var attached: BrowserMediaAttached?
            var keeping = false
            var config: EncoderConfig?
            var kept: [EncodedFrame] = []
        }

        let connection: UUID
        let media: BrowserMedia
        private let state = Mutex(State())

        /// `connection`: another viewer's to watch a second surface of the same tab on one connection (#418).
        init(media: BrowserMedia, connection: UUID = UUID()) {
            self.media = media
            self.connection = connection
        }

        static func nowUs() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1000 }

        var received: [Received] { state.withLock { $0.received } }
        var ended: [BrowserMediaEnded] { state.withLock { $0.ended } }
        var mark: Int { state.withLock { $0.received.count } }
        var attached: BrowserMediaAttached? { state.withLock { $0.attached } }

        func frames(after mark: Int = 0) -> [(seq: UInt32, keyframe: Bool, refresh: Bool, ptsUs: UInt64, bytes: Int, receiptUs: UInt64)] {
            received.dropFirst(mark).compactMap {
                if case let .frame(seq, key, refresh, pts, bytes) = $0.item { (seq, key, refresh, pts, bytes, $0.receiptUs) } else { nil }
            }
        }

        func configs(after mark: Int = 0) -> [(width: Int, height: Int)] {
            received.dropFirst(mark).compactMap { if case let .config(w, h, _) = $0.item { (w, h) } else { nil } }
        }

        /// The codec of every config, in order.
        var codecs: [SimulatorCodec] { received.compactMap { if case let .config(_, _, codec) = $0.item { codec } else { nil } } }

        func attach(_ service: BrowserService, tab: BrowserTabID, maxPixels: Int, maxFps: Int = 60, surface: BrowserSurface? = nil,
                    codecs: [SimulatorCodec] = [.h264]) async throws {
            let params = BrowserMediaAttachParams(tabID: tab, maxPixels: maxPixels, maxFps: maxFps, codecs: codecs, surface: surface)
            let attached = try await service.attachMedia(params, connection: connection)
            state.withLock { $0.attached = attached }
            await lane(.start(version: SimulatorLaneMessage.laneVersion, epoch: attached.epoch, maxLongSide: 0, codecPrefs: [.h264]))
        }

        func lane(_ message: SimulatorLaneMessage) async {
            guard let attached, let data = TerminalData(frame: message.frame(streamID: attached.streamID)) else { return }
            await media.route(connection: connection, data: data, isRemote: false, topics: [], send: send)
        }

        /// Acks off (a slow consumer: frames arrive, acks don't) or back on (every withheld seq acked at once).
        func setAcking(_ on: Bool) async {
            let late = state.withLock { s -> [UInt32] in
                s.acking = on
                defer { if on { s.unacked = [] } }
                return on ? s.unacked : []
            }
            guard let epoch = attached?.epoch else { return }
            for seq in late { await lane(.ack(epoch: epoch, seq: seq, receiptUs: Self.nowUs())) }
        }

        /// From the next config on, the newest one and its frames are kept to be decoded.
        func keepVideo() { state.withLock { $0.keeping = true } }
        var video: (config: EncoderConfig, frames: [EncodedFrame])? { state.withLock { s in s.config.map { ($0, s.kept) } } }

        /// Gated: frame sends park (never return) until ungated: a stalled connection.
        func setGated(_ on: Bool) {
            let waiting = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.gated = on
                guard !on else { return [] }
                defer { s.parked = [] }
                return s.parked
            }
            waiting.forEach { $0.resume() }
        }

        var send: LaneSend {
            { [self] frame in
                let now = Self.nowUs()
                if let data = TerminalData(frame: frame), let message = SimulatorLaneMessage(data: data) {
                    let ack = state.withLock { s -> (UInt32, UInt32)? in
                        switch message {
                        case let .config(codec, w, h, _, _, _, sets):
                            if s.keeping {
                                s.config = EncoderConfig(codec: codec, pixelWidth: Int(w), pixelHeight: Int(h), parameterSets: sets)
                                s.kept = []
                            }
                            s.received.append(Received(item: .config(width: Int(w), height: Int(h), codec: codec), receiptUs: now))
                        case let .frame(seq, key, pts, payload, refresh, _, _):
                            if s.config != nil { s.kept.append(EncodedFrame(payload: payload, keyframe: key)) }
                            s.received.append(Received(item: .frame(seq: seq, keyframe: key, refresh: refresh, ptsUs: pts, bytes: payload.count),
                                                       receiptUs: now))
                            guard let epoch = s.attached?.epoch else { return nil }
                            if s.acking { return (epoch, seq) }
                            s.unacked.append(seq)
                        default: break
                        }
                        return nil
                    }
                    if let (epoch, seq) = ack {
                        // Off the delivery: the media actor awaits this send.
                        Task { await self.lane(.ack(epoch: epoch, seq: seq, receiptUs: now)) }
                    }
                    await withCheckedContinuation { continuation in
                        let parked = state.withLock { s -> Bool in
                            guard s.gated else { return false }
                            s.parked.append(continuation)
                            return true
                        }
                        if !parked { continuation.resume() }
                    }
                } else if let envelope = try? Envelope(frame: frame), case .browserMediaEnded(let ended) = envelope {
                    state.withLock { $0.ended.append(ended) }
                }
            }
        }
    }

    /// A daemon-side browser service on the real host's client: store + session + one browser tab at `path`.
    struct MediaRig: Sendable {
        let host: Host
        let store: StateStore
        let service: BrowserService
        let media: BrowserMedia
        let tab: BrowserTabID

        func viewer() -> MediaViewer { MediaViewer(media: media) }

        func stats() async throws -> [String: String] {
            try await host.client.send(BrowserHostRequest(op: "stats")).result ?? [:]
        }

        /// The host tab's pane size (points) and backing scale.
        func geometry(width: Int, height: Int, scale: Int = 1) async throws {
            _ = try await host.client.send(BrowserHostRequest(op: "geometry", tab: tab.local,
                                                              args: ["w": String(width), "h": String(height), "scale": String(scale)]))
        }
    }

    func withMediaRig(path: String = "/index.html", stallTimeout: Duration = .seconds(5),
                      _ body: (MediaRig) async throws -> Void) async throws {
        try await withHost { host in
            let temp = try TempDir()
            defer { temp.remove() }
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createDirectories()
            let hub = EventHub()
            let store = StateStore(paths: paths, hub: hub)
            let project = Project(id: ProjectID(host: Self.mediaHost, local: "p"), name: "p", path: temp.url.path, isGitRepository: false)
            _ = try await store.addProject(at: project.path) { project }
            let session = Session(id: SessionID(host: Self.mediaHost, local: "s"), projectID: project.id, name: "s", workspace: .root,
                                  status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 1), lastActivityAt: Date(timeIntervalSince1970: 1))
            try await store.insert(session)
            let tab = try await store.openBrowserTab(url: host.url(path), region: .side, in: session.id,
                                                     newID: BrowserTabID(host: Self.mediaHost, local: "b"))
            let service = BrowserService(store: store, hub: hub, client: host.client)
            await service.installMedia(ids: VideoStreamIDs(), stallTimeout: stallTimeout)
            await service.start()
            let media = try #require(await service.media)
            do {
                try await body(MediaRig(host: host, store: store, service: service, media: media, tab: tab))
            } catch {
                await service.stop()
                throw error
            }
            await service.stop()
        }
    }

    static func waitFor(_ what: String, _ condition: @Sendable () async -> Bool) async throws {
        guard await eventually(condition) else { throw NoEvent(description: "timed out waiting for \(what)") }
    }

    // 12 (#317): two viewers with their own budgets on one tab: config then a keyframe first, frames flow with acks,
    // keyframe request answered, a pane resize gives both a new config of the new aspect, a re-attach with a smaller
    // budget (supersede, epoch 2) a smaller config, detach leaves no host session.
    @Test func mediaFramesReachViewersWithinTheirBudgets() async throws {
        try await withMediaRig { rig in
            let big = rig.viewer(), small = rig.viewer()
            try await big.attach(rig.service, tab: rig.tab, maxPixels: 1280 * 720)
            try await Self.waitFor("first frame of the big viewer") { !big.frames().isEmpty }
            guard case .config(let w, let h, _)? = big.received.first?.item, let first = big.frames().first else {
                Issue.record("first lane message is no config: \(big.received.prefix(2))")
                return
            }
            #expect(first.keyframe && w * h <= 1280 * 720 && w * h > 0, "\(w)x\(h) \(first)")
            try await small.attach(rig.service, tab: rig.tab, maxPixels: 320 * 180)
            try await Self.waitFor("first frame of the small viewer") { !small.frames().isEmpty }
            let smallConfig = try #require(small.configs().first)
            #expect(small.frames().first?.keyframe == true && smallConfig.width * smallConfig.height <= 320 * 180, "\(smallConfig)")
            #expect(try await rig.stats()["media_sessions"] == "2")

            try await Task.sleep(for: .seconds(1))
            let mark = big.mark
            try await Task.sleep(for: .seconds(2))
            let flowed = big.frames(after: mark).count
            #expect(flowed >= 40, "≥ 20 frames/s with acks (rAF page): \(flowed) in 2 s")
            #expect(!small.frames(after: 0).isEmpty)

            let keyMark = big.mark
            await big.lane(.keyframeRequest)
            try await Self.waitFor("keyframe after a request") { big.frames(after: keyMark).contains { $0.keyframe } }

            // Portrait pane: both viewers get a config of the new aspect.
            let resizeMark = (big.mark, small.mark)
            try await rig.geometry(width: 500, height: 700)
            try await Self.waitFor("portrait configs") {
                big.configs(after: resizeMark.0).contains { $0.height > $0.width } && small.configs(after: resizeMark.1).contains { $0.height > $0.width }
            }

            // Budget change: re-attach (same stream, epoch 2) at a smaller budget.
            let stream = try #require(big.attached?.streamID)
            let budgetMark = big.mark
            try await big.attach(rig.service, tab: rig.tab, maxPixels: 320 * 240)
            #expect(big.attached?.streamID == stream && big.attached?.epoch == 2)
            try await Self.waitFor("smaller config after the re-attach") {
                big.configs(after: budgetMark).contains { $0.width * $0.height <= 320 * 240 } && big.frames(after: budgetMark).first?.keyframe == true
            }

            try await rig.service.detachMedia(BrowserMediaDetachParams(tabID: rig.tab), connection: big.connection)
            try await rig.service.detachMedia(BrowserMediaDetachParams(tabID: rig.tab), connection: small.connection)
            #expect(await rig.media.sessionCount() == 0)
            try await Self.waitFor("no host media session") { (try? await rig.stats()["media_sessions"]) == "0" }
            #expect(big.ended.isEmpty && small.ended.isEmpty, "detach sends no ended envelope")
        }
    }

    // #418: the tab's inspector as video beside its page on one connection: its surface streams config + keyframe, and
    // closing the inspector ends only that stream (`tabGone`) while the page's frames go on.
    @Test func inspectorSurfaceFramesArrive() async throws {
        try await withMediaRig { rig in
            let page = rig.viewer()
            try await page.attach(rig.service, tab: rig.tab, maxPixels: 640 * 360)
            try await Self.waitFor("first page frame") { !page.frames().isEmpty }
            try await rig.service.openInspector(BrowserTabTarget(tabID: rig.tab))
            let inspector = MediaViewer(media: rig.media, connection: page.connection)
            try await inspector.attach(rig.service, tab: rig.tab, maxPixels: 640 * 360, surface: .inspector)
            try await Self.waitFor("first inspector frame") { inspector.frames().contains { $0.keyframe } }
            #expect(inspector.configs().first.map { $0.width * $0.height <= 640 * 360 && $0.width > 0 } == true)
            #expect(try await rig.stats()["media_sessions"] == "2")
            try await rig.service.closeInspector(BrowserTabTarget(tabID: rig.tab))
            let stream = try #require(inspector.attached?.streamID)
            try await Self.waitFor("the inspector stream ended") { !inspector.ended.isEmpty }
            #expect(inspector.ended == [BrowserMediaEnded(tabID: rig.tab, streamID: stream, reason: .tabGone)])
            let mark = page.mark
            try await Self.waitFor("page frames after the close") { !page.frames(after: mark).isEmpty }
            #expect(page.ended.isEmpty)
            try await Self.waitFor("one host media session") { (try? await rig.stats()["media_sessions"]) == "1" }
        }
    }

    // 13 (#317): a slow consumer (acks withheld): the sender holds the encoder, abandons the unacked frames (rate cut,
    // recovery frame asked), and once acks come back recovery frames and steady frames flow again. A stalled consumer
    // (sends never return) ends `stalled`.
    @Test func mediaHoldsAbandonsAndRecoversForASlowConsumer() async throws {
        try await withMediaRig(path: "/index.html?noise", stallTimeout: .seconds(2)) { rig in
            let viewer = rig.viewer()
            try await viewer.attach(rig.service, tab: rig.tab, maxPixels: 1280 * 720)
            try await Self.waitFor("first frame") { !viewer.frames().isEmpty }
            try await Task.sleep(for: .milliseconds(500))
            let baseMark = viewer.mark
            try await Task.sleep(for: .seconds(1))
            let baseline = viewer.frames(after: baseMark).count
            let start = try #require(await rig.media.senderState(connection: viewer.connection, tab: rig.tab)?.bitrate)

            await viewer.setAcking(false)
            let media = rig.media, connection = viewer.connection, tab = rig.tab
            try await Self.waitFor("held with acks withheld") {
                await media.senderState(connection: connection, tab: tab)?.held == true
            }
            try await Self.waitFor("rate cut by an abandon") {
                (await media.senderState(connection: connection, tab: tab)?.bitrate ?? .max) < start
            }
            let recoverMark = viewer.mark
            await viewer.setAcking(true)
            try await Self.waitFor("a recovery frame once acks are back") {
                viewer.frames(after: recoverMark).contains { $0.keyframe || $0.refresh }
            }
            try await Task.sleep(for: .milliseconds(500))
            let steadyMark = viewer.mark
            try await Task.sleep(for: .seconds(1))
            let steady = viewer.frames(after: steadyMark).count
            let after = await media.senderState(connection: connection, tab: tab)
            print("MEASURED media slow consumer (noise page): \(baseline) frames/s before, \(steady) frames/s after recovery, bitrate \(start) -> \(after?.bitrate ?? 0), held \(after?.held ?? false)")
            // The noise page casts slowly (JPEG of random pixels; measured 7 frames/s): compare with its own baseline.
            #expect(steady >= 3 && steady * 2 >= baseline, "frames flow again after recovery: \(steady) in 1 s vs \(baseline) before")

            // Stalled: a send that never returns ends the stream after the stall timeout (2 s here).
            viewer.setGated(true)
            try await Self.waitFor("ended stalled") { viewer.ended.map(\.reason) == [.stalled] }
            viewer.setGated(false)
            #expect(await media.sessionCount() == 0)
            try await Self.waitFor("no host media session") { (try? await rig.stats()["media_sessions"]) == "0" }
        }
    }

    // 14 (#317): host SIGKILL → relaunch (next request) → the session restarts with a new sid and a keyframe, no ended
    // envelope; remote input (person origin) lands: click (trusted mousedown → title), text into the field, selectAll +
    // copy returns it.
    @Test func mediaRestartsAfterAHostKillAndRemoteInputLands() async throws {
        try await withMediaRig(path: "/index.html?remote") { rig in
            let viewer = rig.viewer()
            try await viewer.attach(rig.service, tab: rig.tab, maxPixels: 1280 * 720)
            try await Self.waitFor("first frame") { !viewer.frames().isEmpty }
            let media = rig.media, connection = viewer.connection, tab = rig.tab
            let sid1 = try #require(await media.sid(connection: connection, tab: tab))
            let pid = try #require(rig.host.hostPID())
            let client = rig.host.client
            #expect(kill(pid, SIGKILL) == 0)
            try await Self.waitFor("client restarting") { await client.status == .restarting }
            let mark = viewer.mark
            _ = try await client.send(BrowserHostRequest(op: BrowserHostOp.hello))
            try await Self.waitFor("new sid after the relaunch") {
                await media.sid(connection: connection, tab: tab).map { $0 != sid1 } ?? false
            }
            try await Self.waitFor("keyframe from the relaunched host") {
                viewer.frames(after: mark).first?.keyframe == true
            }
            #expect(viewer.ended.isEmpty, "a relaunch keeps the stream")
            #expect(rig.host.hostPID() != pid)

            // Remote input (pane 1000x700 pt, zoom 0): #hit is CSS 0,0 200x120, #field 0,400 300x30.
            let titleMark = rig.host.mark
            let down = BrowserRemoteInput.mouse(.init(type: .down, button: .left, x: 0.05, y: 0.05, clicks: 1, modifiers: 0))
            let up = BrowserRemoteInput.mouse(.init(type: .up, button: .left, x: 0.05, y: 0.05, clicks: 1, modifiers: 0))
            _ = try await rig.service.remoteInput(tab, down)
            _ = try await rig.service.remoteInput(tab, up)
            _ = try await rig.host.event(BrowserHostEventName.title, tab: tab.local, after: titleMark) { $0.data["title"] == "clicks 1" }
            let fieldY = 415.0 / 700
            _ = try await rig.service.remoteInput(tab, .mouse(.init(type: .down, button: .left, x: 0.1, y: fieldY, clicks: 1, modifiers: 0)))
            _ = try await rig.service.remoteInput(tab, .mouse(.init(type: .up, button: .left, x: 0.1, y: fieldY, clicks: 1, modifiers: 0)))
            let textMark = rig.host.mark
            _ = try await rig.service.remoteInput(tab, .text("hello remote"))
            _ = try await rig.host.event(BrowserHostEventName.title, tab: tab.local, after: textMark) { $0.data["title"] == "len 12" }
            let selectAll = BrowserRemoteInput.key(.init(type: .down, vk: 65, code: "KeyA", key: "a", text: "", modifiers: 8, commands: ["selectAll"]))
            _ = try await rig.service.remoteInput(tab, selectAll)
            let copied = try await rig.service.remoteInput(tab, .copy)
            #expect(copied?.text == "hello remote")
        }
    }

    // #1528: a looping animation on a good link reaches full colour; a viewer that stops answering drops to H.264 and, once
    // it answers again, comes back.
    @Test func fullColourOnAGoodLink() async throws {
        try await withMediaRig { rig in
            let viewer = rig.viewer()
            try await viewer.attach(rig.service, tab: rig.tab, maxPixels: 1280 * 720, codecs: [.hevc444, .h264])
            try await Self.waitFor("full colour") { viewer.codecs == [.h264, .hevc444] }
            // From its config on: the keyframe may be in already.
            let up = try #require(viewer.received.firstIndex { if case .config(_, _, .hevc444) = $0.item { true } else { false } })
            try await Self.waitFor("full colour frames") { viewer.frames(after: up).count > 30 }
            #expect(viewer.frames(after: up).first?.keyframe == true)
            #expect(viewer.frames(after: up).dropFirst().filter(\.keyframe).isEmpty)
            await viewer.setAcking(false)
            try await Self.waitFor("H.264 again") { viewer.codecs == [.h264, .hevc444, .h264] }
            await viewer.setAcking(true)
            try await Self.waitFor("full colour again") { viewer.codecs == [.h264, .hevc444, .h264, .hevc444] }
            #expect(viewer.ended.isEmpty)
            #expect(try await rig.stats()["media_sessions"] == "1")
        }
    }

    // #1528: the page's own colours come out of the received video. 4:2:0 anywhere on the way (Chromium's JPEG, the encoder)
    // turns columns one pixel wide purple.
    @Test func fullColourKeepsThePagesColours() async throws {
        try await withMediaRig(path: "/colour.html") { rig in
            try await rig.service.reload(BrowserTabTarget(tabID: rig.tab), origin: .person)
            try await rig.geometry(width: 640, height: 400)
            let viewer = rig.viewer()
            viewer.keepVideo()
            try await viewer.attach(rig.service, tab: rig.tab, maxPixels: 1280 * 800, codecs: [.hevc444, .h264])
            /// The least red - blue on red columns and blue - red on blue ones, in the middle of the strip.
            func contrast(_ codec: SimulatorCodec) async throws -> Int {
                try await Self.waitFor("\(codec) frames") { viewer.video.map { $0.config.codec == codec && $0.frames.count > 30 } ?? false }
                let video = try #require(viewer.video)
                let last = try #require(try await RoundTrip.decodeOffPool(video.frames, config: video.config).last)
                let row = last.width * 4 * 20
                func signed(_ x: Int) -> Int { Int(last.pixels[row + x * 4 + 2]) - Int(last.pixels[row + x * 4]) }
                return (200..<400).map { signed($0) * ($0 % 2 == 0 ? 1 : -1) }.min() ?? 0
            }
            let first = try await contrast(.h264), full = try await contrast(.hevc444)
            print("MEASURED colour columns: \(first) in H.264, \(full) in 4:4:4")
            #expect(first < 60 && full > 150)
        }
    }

    // #325: the cast alone on dense coloured text scrolling every frame (printed). Through DevTools it took 3.5 cores.
    @Test func castMeasurements() async throws {
        try await withMediaRig(path: "/colour.html") { rig in
            try await rig.service.reload(BrowserTabTarget(tabID: rig.tab), origin: .person)
            for scale in [1, 2] {
                try await rig.geometry(width: 1280, height: 800, scale: scale)
                // Host and all its Chromium processes, % of one core (#325); first the page alone, with no cast.
                func runCPU() -> Int64 { rig.host.pids().map(Self.cpuNanoseconds).reduce(0, +) }
                func percent(_ since: Int64) -> String { String(format: "%.0f", Double(runCPU() - since) / 4e9 * 100) }
                try await Task.sleep(for: .seconds(1))
                let idle = runCPU()
                try await Task.sleep(for: .seconds(4))
                print("MEASURED cast scale \(scale) none: run_cpu=\(percent(idle))")
                func cast(_ args: [String: String]) async throws -> [String: String] {
                    try await rig.host.client.send(BrowserHostRequest(op: "screencast", tab: rig.tab.local, args: args)).result ?? [:]
                }
                _ = try await cast(["on": "true", "maxw": String(1280 * scale), "maxh": String(800 * scale)])
                let start = runCPU()
                try await Task.sleep(for: .seconds(4))
                let run = percent(start)
                let sum = try await cast(["on": "false"])
                let keys = ["captured_fps", "delivered_fps", "copy_ms_avg", "encode_ms_avg", "cpu_pct_one_core"]
                print("MEASURED cast scale \(scale): run_cpu=\(run)", keys.map { "\($0)=\(sum[$0] ?? "?")" }.joined(separator: " "))
                #expect(Double(sum["delivered_fps"] ?? "").map { $0 > 45 } ?? false)
                #expect(Double(run).map { $0 < 150 } ?? false)
            }
        }
    }

    // 15 (#317): measurements (printed, recorded in helpers/browser-host/AGENTS.md). Rows: pane 1280x800 pt at scale 1
    // and 2 (retina), 1 and 2 viewers, each with budget = the pane's pixels, 60 fps, immediate acks; 5 s after a 1 s
    // settle: delivered fps per viewer, kbps, encoded size, host process CPU (% of one core) and all of this run's
    // processes, pts→receipt latency p50/p99 (encoder input → the daemon's lane send, CLOCK_UPTIME_RAW on both sides).
    // Then click → next frame on the still page (nothing animates: the first frame after a trusted mousedown repaint).
    @Test func mediaMeasurements() async throws {
        try await withMediaRig { rig in
            // The host tab first (geometry needs it).
            try await rig.service.reload(BrowserTabTarget(tabID: rig.tab), origin: .person)
            for scale in [1, 2] {
                try await rig.geometry(width: 1280, height: 800, scale: scale)
                let budget = 1280 * 800 * scale * scale
                var viewers: [MediaViewer] = []
                for count in [1, 2] {
                    while viewers.count < count {
                        let viewer = rig.viewer()
                        try await viewer.attach(rig.service, tab: rig.tab, maxPixels: budget)
                        viewers.append(viewer)
                    }
                    let watching = viewers
                    try await Self.waitFor("frames for every viewer") { watching.allSatisfy { !$0.frames().isEmpty } }
                    try await Task.sleep(for: .seconds(1))
                    try await measure(rig, viewers: viewers, label: "1280x800 pt scale \(scale), \(count) viewer(s), budget \(budget)")
                }
                for viewer in viewers {
                    try await rig.service.detachMedia(BrowserMediaDetachParams(tabID: rig.tab), connection: viewer.connection)
                }
                try await Self.waitFor("no host media session") { (try? await rig.stats()["media_sessions"]) == "0" }
            }

            // Click → frame on the still page.
            let still = try await rig.store.openBrowserTab(url: rig.host.url("/still.html"), region: .side,
                                                           in: SessionID(host: Self.mediaHost, local: "s"),
                                                           newID: BrowserTabID(host: Self.mediaHost, local: "still"))
            let viewer = rig.viewer()
            try await viewer.attach(rig.service, tab: still, maxPixels: 1280 * 720)
            try await Self.waitFor("still page first frame") { !viewer.frames().isEmpty }
            try await Task.sleep(for: .milliseconds(500))
            var latencies: [Double] = []
            for _ in 0..<15 {
                let mark = viewer.mark
                let t0 = MediaViewer.nowUs()
                _ = try await rig.service.remoteInput(still, .mouse(.init(type: .down, button: .left, x: 0.5, y: 0.5, clicks: 1, modifiers: 0)))
                try await Self.waitFor("frame after a click") { !viewer.frames(after: mark).isEmpty }
                if let next = viewer.frames(after: mark).first { latencies.append(Double(next.receiptUs - t0) / 1000) }
                _ = try await rig.service.remoteInput(still, .mouse(.init(type: .up, button: .left, x: 0.5, y: 0.5, clicks: 1, modifiers: 0)))
                // No frame for 250 ms: one trailing this click never lands after the next sample's mark.
                var settled = viewer.mark
                while await !staysFalse(for: .milliseconds(250), { viewer.mark != settled }) { settled = viewer.mark; try Task.checkCancellation() }
            }
            print(String(format: "MEASURED media click→frame (still page, 1000x700 pt, remoteinput down → first lane frame) n=%d p50=%.1f ms p90=%.1f ms max=%.1f ms",
                         latencies.count, Self.percentile(latencies, 0.5), Self.percentile(latencies, 0.9), latencies.max() ?? 0))
            #expect(latencies.count == 15)
        }
    }

    private func measure(_ rig: MediaRig, viewers: [MediaViewer], label: String) async throws {
        let pid = try #require(rig.host.hostPID())
        let all = rig.host.pids()
        let marks = viewers.map(\.mark)
        let hostCPU0 = Self.cpuNanoseconds(pid), allCPU0 = all.map(Self.cpuNanoseconds).reduce(0, +)
        let wall0 = ContinuousClock.now
        try await Task.sleep(for: .seconds(5))
        let seconds = Self.seconds(ContinuousClock.now - wall0)
        let hostCPU = Double(Self.cpuNanoseconds(pid) - hostCPU0) / 1e9 / seconds * 100
        let allCPU = Double(all.map(Self.cpuNanoseconds).reduce(0, +) - allCPU0) / 1e9 / seconds * 100
        for (index, viewer) in viewers.enumerated() {
            let frames = viewer.frames(after: marks[index])
            let latency = frames.map { Double(Int64($0.receiptUs) - Int64($0.ptsUs)) / 1000 }
            let size = viewer.configs().last.map { "\($0.width)x\($0.height)" } ?? "?"
            print(String(format: "MEASURED media %@ viewer %d: fps=%.1f kbps=%.0f enc=%@ pts→receipt p50=%.1f ms p99=%.1f ms host_cpu=%.0f%% run_cpu=%.0f%%",
                         label, index + 1, Double(frames.count) / seconds, Double(frames.map(\.bytes).reduce(0, +)) * 8 / seconds / 1000, size,
                         Self.percentile(latency, 0.5), Self.percentile(latency, 0.99), hostCPU, allCPU))
            #expect(frames.count >= Int(seconds * 15), "\(label) viewer \(index + 1): \(frames.count) frames")
        }
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count - 1) * p))]
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// User + system CPU time of `pid` (0 when gone).
    static func cpuNanoseconds(_ pid: pid_t) -> Int64 {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return 0 }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Int64((info.pti_total_user &+ info.pti_total_system) * UInt64(max(base.numer, 1)) / UInt64(max(base.denom, 1)))
    }
}
