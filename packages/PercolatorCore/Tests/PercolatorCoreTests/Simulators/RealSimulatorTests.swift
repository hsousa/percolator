import Foundation
import ImageIO
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Opt-in (`PERCOLATOR_REAL_SIMULATOR=1`): the real `percolator-sim-worker` against a real simulator this test creates,
/// boots, then shuts down and deletes (also on failure or a tripped time limit). Never touches any other device. Skipped by a plain `scripts/test.sh`.
@Suite(.serialized, .videoToolboxExclusive, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_SIMULATOR"] == "1"), .timeLimit(.minutes(5)))
struct RealSimulatorTests {
    /// Boot + `bootstatus` take longer than the daemon's 30 s simctl deadline.
    let simctl = ProcessSimctlRunner(deadline: .seconds(240))
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    @Test func workerDrivesARealSimulator() async throws {
        let executable = try #require(BundledExecutable.locate("percolator-sim-worker"), "percolator-sim-worker isn't built")
        let udid = try await createDevice()
        let client = SimWorkerClient(executable: executable, udid: udid)
        var thrown: (any Error)?
        do {
            try await exercise(udid: udid, client: client)
        } catch {
            thrown = error
        }
        // Always stop the worker and remove our own device, whatever the body did. Detached: when `.timeLimit` trips the
        // test task is cancelled, and a cancelled simctl call would throw at once and leak the device.
        let simctl = simctl
        await Task.detached {
            await client.stop()
            _ = try? await simctl.run(["shutdown", udid])
            _ = try? await simctl.run(["delete", udid])
        }.value
        if let thrown { throw thrown }
    }

    private func exercise(udid: String, client: SimWorkerClient) async throws {
        _ = try await simctl.run(["boot", udid])
        _ = try await simctl.run(["bootstatus", udid, "-b"])

        let hello = try await client.send(SimWorkerRequest(op: "hello", args: [:]))
        #expect(hello.ok, "hello: \(hello.message ?? "")")
        let capabilities = try await client.capabilities()
        try #require(capabilities.contains("framebuffer"), "capabilities: \(capabilities.sorted()), hello: \(hello.result ?? [:])")

        // Frame: the display may come up a moment after bootstatus.
        var frame = try await client.send(SimWorkerRequest(op: "frame", args: ["timeoutMs": "10000"]))
        _ = try await waitFor {
            if frame.ok { return true }
            // Asked again 2 s apart (each ask itself waits up to 10 s for a frame).
            do { try await Task.sleep(for: .seconds(2)) } catch {}
            frame = try await client.send(SimWorkerRequest(op: "frame", args: ["timeoutMs": "10000"]))
            return frame.ok
        }
        try #require(frame.ok, "frame: \(frame.message ?? "")")
        let result = try #require(frame.result)
        let width = try #require(result["width"].flatMap(Int.init)), height = try #require(result["height"].flatMap(Int.init))
        let data = try #require(result["data"].flatMap { Data(base64Encoded: $0) })
        #expect(result["format"] == "BGRA")
        #expect(result["bytesPerRow"] == String(width * 4))
        #expect(width > 0 && height > 0)
        #expect(data.count == width * height * 4)
        #expect(data.contains { $0 != 0 }, "frame is all zero")
        // The frame is the main display, portrait: same size as the daemon's own screenshot before any rotation.
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in UnavailableWorker() }, attachments: RecordingAttacher())
        let png = try await service.screenshot(SimulatorScreenshotParams(sessionID: session, udid: udid, attachTo: nil)).png
        let (shotWidth, shotHeight) = try #require(Self.pixelSize(png), "screenshot: \(png.count) bytes")
        #expect(shotWidth == width && shotHeight == height, "screenshot \(shotWidth)x\(shotHeight), frame \(width)x\(height)")

        if capabilities.contains("hid") {
            for phase in ["down", "up"] {
                let touch = try await client.send(SimWorkerRequest(op: "touch", args: ["phase": phase, "x": "0.5", "y": "0.5", "pointer": "0"]))
                #expect(touch.ok, "touch \(phase): \(touch.message ?? "")")
            }
        } else {
            Issue.record("hid not advertised: \(hello.result ?? [:])")
        }

        if capabilities.contains("axSettings") {
            let set = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "reduceMotion", "value": "on"]))
            #expect(set.ok, "axSet: \(set.message ?? "")")
            let get = try await client.send(SimWorkerRequest(op: "axGet", args: ["key": "reduceMotion"]))
            #expect(get.ok, "axGet: \(get.message ?? "")")
            #expect(get.result?["reduceMotion"] == "on", "axGet result: \(get.result ?? [:])")
            // Every colour filter: set (the worker checks the read-back), get, then back to none.
            for filter in ["grayscale", "protanopia", "deuteranopia", "tritanopia", "none"] {
                let set = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "colorFilter", "value": filter]))
                #expect(set.ok, "axSet colorFilter \(filter): \(set.message ?? "")")
                let get = try await client.send(SimWorkerRequest(op: "axGet", args: ["key": "colorFilter"]))
                #expect(get.result?["colorFilter"] == filter, "axGet colorFilter after \(filter): \(get.result ?? [:])")
            }
        } else {
            Issue.record("axSettings not advertised: \(hello.result ?? [:])")
        }

        let control = SimulatorControlService(simctl: simctl, workers: { _ in client })
        for appearance in ["dark", "light"] {
            try await control.apply(SimulatorControlParams(sessionID: session, udid: udid, setting: .appearance, value: appearance))
            let shown = try await simctl.run(["ui", udid, "appearance"])
            #expect(Self.text(shown) == appearance)
            // Read-back (#290): the getters' real output parses; with the AX helper, axStatus too.
            let axSettings = capabilities.contains("axSettings")
            let values = await SimulatorReadback.read(udid: udid, simctl: simctl, worker: client, axSettings: axSettings)
            #expect(values.appearance == appearance, "read-back: \(values)")
            #expect(values.contentSize != nil, "read-back: \(values)")
            #expect(values.increaseContrast != nil, "read-back: \(values)")
            // Values only checked to parse: one live run read reduceMotion "off" right after the axSet "on" + colour
            // filter loop above (the next run read "on"): the helper is a fresh process per call and may see a stale
            // preference briefly.
            if axSettings {
                #expect(values.reduceMotion != nil && values.reduceTransparency != nil && values.buttonShapes != nil
                        && values.voiceOver != nil && values.colorFilter != nil, "read-back: \(values)")
            }
        }

        try await exerciseRing(udid: udid, client: client, frameSize: (width, height))
    }

    /// The shared-memory frame ring and the video lane against the real worker: attach with a ring, size, heartbeat, pixels,
    /// a real VideoToolbox keyframe through `VideoEncodeLane`, and unlink on detach.
    private func exerciseRing(udid: String, client: SimWorkerClient, frameSize: (width: Int, height: Int)) async throws {
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in client }, attachments: RecordingAttacher())
        let params = SimulatorDeviceParams(sessionID: session, udid: udid)
        let attached = try await service.attach(params, wantsRing: true)
        let name = try #require(attached.ringName, "attach returned no ring: \(attached)")
        #expect(attached.width > 0 && attached.height > 0)
        let sameSize = attached.width == frameSize.width && attached.height == frameSize.height
        let swapped = attached.width == frameSize.height && attached.height == frameSize.width
        #expect(sameSize || swapped, "ring \(attached.width)x\(attached.height), frame \(frameSize)")

        let ring = try FrameRing(name: name)
        defer { ring.close() }
        #expect(ring.header.width == attached.width && ring.header.height == attached.height)
        // A static home screen still heartbeats: the counter advances without any touch.
        let first = ring.header.frameCounter
        #expect(await waitFor { ring.header.frameCounter > first }, "frameCounter stuck at \(first)")
        var snapshot = ring.latestStable()
        _ = await waitFor {
            snapshot = ring.latestStable()
            return snapshot != nil
        }
        let stable = try #require(snapshot, "no stable slot")
        #expect(stable.pixels.contains { $0 != 0 }, "ring pixels are all zero")

        if VideoToolboxProbe.canEncode { try await exerciseLane(udid: udid, service: service) }

        try await service.detach(params)
        #expect(throws: FrameRingError.self) { _ = try FrameRing(name: name) }
    }

    /// A lane over the real ring with the real encoder: `config`, then a keyframe that decodes to non-uniform pixels; the
    /// encoder stops when its subscriber leaves.
    private func exerciseLane(udid: String, service: SimulatorService) async throws {
        let source = try #require(await ServiceRingSource.open(udid: udid, service: service), "lane could not map the ring")
        let lane = VideoEncodeLane(udid: udid, ring: source, makeEncoder: { VideoToolboxEncoder() },
                                   isBooted: { await service.isBooted(udid: udid) })
        let connection = UUID()
        let inbox = LaneInbox()
        await lane.start(connection: connection, message: .start(version: SimulatorLaneMessage.laneVersion, epoch: 1, maxLongSide: 0, codecPrefs: [.h264]),
                         streamID: SimulatorWire.streamFlag | 1, send: inbox.send)
        #expect(await pollUntil { !inbox.configs.isEmpty && !inbox.frames.isEmpty }, "no config + frame; stops \(inbox.stops)")
        guard case let .config(codec, pixelWidth, pixelHeight, _, _, _, parameterSets)? = inbox.configs.first else {
            Issue.record("no config message")
            await lane.connectionEnded(connection)
            return
        }
        let frame = try #require(inbox.frames.first)
        #expect(frame.keyframe, "first frame is not a keyframe")
        #expect(!frame.payload.isEmpty)
        let config = EncoderConfig(codec: codec, pixelWidth: Int(pixelWidth), pixelHeight: Int(pixelHeight), parameterSets: parameterSets)
        let decoded = try await RoundTrip.decodeOffPool([EncodedFrame(payload: frame.payload, keyframe: true)], config: config)
        #expect(decoded.first.map { $0.width == Int(pixelWidth) && $0.height == Int(pixelHeight) } == true, "decoded size")
        #expect(await lane.encoderCount == 1)
        await lane.connectionEnded(connection)
        #expect(await lane.encoderCount == 0)
        #expect(await lane.subscriberCount == 0)
        await lane.detach()
    }

    /// Newest iOS runtime that `simctl create` accepts for an iPhone type (a runtime can refuse a listed type); `type`
    /// names the only device type to try (e.g. "iPhone Duo").
    func createDevice(type: String? = nil) async throws -> String {
        let listing = try await simctl.run(["list", "runtimes", "-j"])
        let runtimes = try JSONDecoder().decode(RuntimeList.self, from: listing).runtimes
            .filter { $0.isAvailable && $0.platform == "iOS" }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        // First pass: iPhone 17 Pro (single display, live-verified) on the newest runtime that takes it. Then any
        // iPhone, newest types first (simctl lists them oldest first); a foldable (e.g. iPhone Duo, iOS 27.1) has two
        // displays: the daemon's screenshot (`--display=primary`) and the worker's main-display frame aren't size-checked there.
        let passes: [(RuntimeList.DeviceType) -> Bool] = type.map { name in [{ $0.name == name }] }
            ?? [{ $0.name == "iPhone 17 Pro" }, { $0.name != "iPhone 17 Pro" }]
        var refusals: [String] = []
        for pass in passes {
            for runtime in runtimes {
                if let udid = try await create(in: runtime, types: pass, refusals: &refusals) { return udid }
            }
        }
        throw SimctlError.failed(status: 1, message: "no iOS runtime/iPhone pair could be created: \(refusals)")
    }

    private func create(in runtime: RuntimeList.Runtime, types: (RuntimeList.DeviceType) -> Bool,
                        refusals: inout [String]) async throws -> String? {
        let iPhones = runtime.supportedDeviceTypes.filter { $0.productFamily == "iPhone" && types($0) }.reversed()
        for type in iPhones.prefix(3) {
            let name = "Percolator RealSimulatorTests \(UUID().uuidString.prefix(8))"
            do {
                let output = try await simctl.run(["create", name, type.identifier, runtime.identifier])
                let udid = Self.text(output)
                if UUID(uuidString: udid) != nil { return udid }
                refusals.append("\(runtime.name)/\(type.name): \(udid)")
            } catch {
                refusals.append("\(runtime.name)/\(type.name): \(error)")
            }
        }
        return nil
    }

    private static func pixelSize(_ png: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (width, height)
    }

    static func text(_ data: Data) -> String {
        (String(bytes: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `simctl list runtimes -j`, the fields the test reads.
private struct RuntimeList: Decodable {
    struct DeviceType: Decodable { var identifier: String; var name: String; var productFamily: String? }
    struct Runtime: Decodable {
        var identifier: String
        var name: String
        var version: String
        var platform: String?
        var isAvailable: Bool
        var supportedDeviceTypes: [DeviceType]
    }
    var runtimes: [Runtime]
}
