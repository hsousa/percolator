import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// `SimulatorService` frames (#351): `deviceStates().frames` and `simulator.frameImage`, over a stub resolver.
@Suite(.timeLimit(.minutes(1))) struct SimulatorFrameServiceTests {
    static let udid = "6F1D2B3A-0000-4000-8000-0000000000F1"
    static let other = "6F1D2B3A-0000-4000-8000-0000000000F2"
    static let phoneType = "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }
    /// A hello that saw the screens (`framebuffer`): frames resolve only then.
    static let screens: Set<String> = ["hid", "framebuffer"]

    /// Answers fixed frames for `phoneType` (one main, or cover + inner when foldable), none otherwise; counts calls.
    final class StubChrome: DeviceChromeResolving, Sendable {
        private let log = Mutex<[(String, Bool)]>([])
        var calls: [(String, Bool)] { log.withLock { $0 } }
        static func frame(_ screen: SimulatorFrameScreen) -> ResolvedFrame {
            ResolvedFrame(frame: SimulatorFrame(
                id: "id-\(screen.rawValue)", screen: screen, imageWidth: 10, imageHeight: 20,
                screenRect: SimulatorFrameRect(x: 1, y: 1, width: 8, height: 18), screenCornerRadius: 2),
                png: Data("png-\(screen.rawValue)".utf8))
        }
        func frames(deviceType: String, foldable: Bool) async -> [ResolvedFrame] {
            log.withLock { $0.append((deviceType, foldable)) }
            guard deviceType == SimulatorFrameServiceTests.phoneType else { return [] }
            return foldable ? [Self.frame(.cover), Self.frame(.inner)] : [Self.frame(.main)]
        }
    }

    private static func listing(_ entries: [(udid: String, type: String?)]) -> String {
        let devices = entries.map { entry in
            let type = entry.type.map { #","deviceTypeIdentifier":"\#($0)""# } ?? ""
            return #"{"udid":"\#(entry.udid)","name":"Phone","state":"Booted","isAvailable":true\#(type)}"#
        }
        return #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-27-0":[\#(devices.joined(separator: ","))]}}"#
    }

    /// Empty until `ready`, then one main frame; counts calls.
    final class LateChrome: DeviceChromeResolving, Sendable {
        private let state = Mutex((ready: false, calls: 0))
        var calls: Int { state.withLock { $0.calls } }
        func makeReady() { state.withLock { $0.ready = true } }
        func frames(deviceType: String, foldable: Bool) async -> [ResolvedFrame] {
            let ready = state.withLock { $0.calls += 1; return $0.ready }
            return ready ? [StubChrome.frame(.main)] : []
        }
    }

    private func make(_ worker: StubWorker, chrome: any DeviceChromeResolving, types: [(udid: String, type: String?)],
                      frameClock: any Clock<Duration> = ContinuousClock()) -> (SimulatorService, RoutingSimctl) {
        let simctl = RoutingSimctl()
        simctl.on(["list", "devices", "-j"], Self.listing(types))
        let service = SimulatorService(simctl: simctl, workerFactory: { _ in worker }, attachments: RecordingAttacher(),
                                       validator: SimulatorProvider.validateLoose, chrome: chrome, frameClock: frameClock)
        return (service, simctl)
    }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func deviceStatesCarryTheFramesOfAResolvableDeviceType() async throws {
        let chrome = StubChrome()
        let (service, _) = make(StubWorker(capabilities: Self.screens), chrome: chrome, types: [(Self.udid, Self.phoneType)])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        let state = try #require(await service.deviceStates().first)
        #expect(state.frames?.map(\.screen) == [.main])
        // Stable and resolved once per device type.
        #expect(await service.deviceStates().first?.frames == state.frames)
        #expect(chrome.calls.count == 1)
        #expect(chrome.calls.first?.0 == Self.phoneType && chrome.calls.first?.1 == false)
    }

    @Test func framesAreNilForAnUnknownTypeOrAnUnlistedDevice() async throws {
        let chrome = StubChrome()
        let (service, _) = make(StubWorker(capabilities: Self.screens), chrome: chrome, types: [(Self.udid, "com.apple.CoreSimulator.SimDeviceType.Nothing")])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        // Never listed: no type known, nothing asked (no simctl run from `deviceStates`).
        #expect(try #require(await service.deviceStates().first).frames == nil)
        #expect(chrome.calls.isEmpty)
        _ = try await service.list()
        #expect(try #require(await service.deviceStates().first).frames == nil)
        let (bare, _) = make(StubWorker(capabilities: Self.screens), chrome: chrome, types: [(Self.udid, nil)])
        _ = try await bare.attach(device, holder: UUID(), wantsRing: false)
        _ = try await bare.list()
        #expect(try #require(await bare.deviceStates().first).frames == nil)
    }

    @Test func anEmptyResolutionIsRetriedAfterTheIntervalAndAFoundOneIsKept() async throws {
        let chrome = LateChrome()
        let clock = ManualClock()
        let (service, _) = make(StubWorker(capabilities: Self.screens), chrome: chrome, types: [(Self.udid, Self.phoneType)], frameClock: clock)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        #expect(try #require(await service.deviceStates().first).frames == nil)
        #expect(try #require(await service.deviceStates().first).frames == nil)
        #expect(chrome.calls == 1)
        await clock.waitForSleepers(1)
        chrome.makeReady()
        // Not yet: still memoised.
        clock.advance(by: SimulatorService.frameRetry - .seconds(1))
        #expect(try #require(await service.deviceStates().first).frames == nil)
        #expect(chrome.calls == 1)
        clock.advance(by: .seconds(1))
        // The timer task evicts on the service; the next push asks again.
        var frames: [SimulatorFrame]?
        for _ in 0..<50 where frames == nil {
            frames = await service.deviceStates().first?.frames
            if frames == nil { await Task.yield() }
        }
        #expect(frames?.map(\.screen) == [.main])
        #expect(chrome.calls == 2)
        // A non-empty result is kept: no timer, no new call.
        #expect(clock.sleeperCount == 0)
        _ = await service.deviceStates()
        #expect(chrome.calls == 2)
    }

    @Test func aFoldableGetsCoverAndInnerFrames() async throws {
        let chrome = StubChrome()
        let worker = StubWorker(capabilities: Self.screens.union(["fold"]))
        await worker.setReply("foldStatus", result: ["angle": "0.000", "screen": "cover", "degrees": "0"])
        let (service, _) = make(worker, chrome: chrome, types: [(Self.udid, Self.phoneType)])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        #expect(try #require(await service.deviceStates().first).frames?.map(\.screen) == [.cover, .inner])
        #expect(chrome.calls.last?.1 == true)
    }

    /// `litScreen` follows the worker's fold record (the lit screen, not the hinge): cover while `innerLit` is false,
    /// inner once a fold reply names it; nil without a fold record (a plain phone).
    @Test func deviceStatesCarryTheLitScreenFromTheFoldRecord() async throws {
        let worker = StubWorker(capabilities: Self.screens.union(["fold"]))
        await worker.setReply("foldStatus", result: ["angle": "10.000", "screen": "cover", "degrees": "0"])
        let (service, _) = make(worker, chrome: StubChrome(), types: [(Self.udid, Self.phoneType)])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        var state = try #require(await service.deviceStates().first)
        #expect(state.litScreen == .cover)
        #expect(state.hinge == 10)
        // Inner lit at a hinge the angle rule would call closed: the record wins.
        await worker.setReply("fold", result: ["angle": "15.000", "screen": "inner", "degrees": "90"])
        try await service.fold(SimulatorFoldParams(sessionID: session, udid: Self.udid, angle: 15), connection: nil)
        state = try #require(await service.deviceStates().first)
        #expect(state.litScreen == .inner)
        #expect(state.hinge == 15)

        let (phone, _) = make(StubWorker(capabilities: Self.screens), chrome: StubChrome(), types: [(Self.udid, Self.phoneType)])
        _ = try await phone.attach(device, holder: UUID(), wantsRing: false)
        #expect(try #require(await phone.deviceStates().first).litScreen == nil)
    }

    /// A hello before the screens were seen (no `framebuffer`, e.g. answered before the Duo booted, so no `fold` either)
    /// resolves nothing and memoises nothing; the re-read hello with screens resolves the foldable's two frames.
    @Test func unknownScreensResolveNoFramesUntilAHelloSeesThem() async throws {
        let chrome = StubChrome()
        let worker = StubWorker(capabilities: ["hid"])
        let (service, _) = make(worker, chrome: chrome, types: [(Self.udid, Self.phoneType)])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        #expect(try #require(await service.deviceStates().first).frames == nil)
        #expect(chrome.calls.isEmpty)
        #expect(await code {
            _ = try await service.frameImage(SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "id-main"))
        } == .notFound)
        await worker.setCapabilities(Self.screens.union(["fold"]))
        _ = await service.capabilities(udid: Self.udid)
        #expect(try #require(await service.deviceStates().first).frames?.map(\.screen) == [.cover, .inner])
        #expect(chrome.calls.count == 1 && chrome.calls.first?.1 == true)
    }

    @Test func frameImageServesAKnownFrameAndRefusesStaleIdsAndUnattachedDevices() async throws {
        let chrome = StubChrome()
        let (service, _) = make(StubWorker(capabilities: Self.screens), chrome: chrome, types: [(Self.udid, Self.phoneType), (Self.other, Self.phoneType)])
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        let image = try await service.frameImage(SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "id-main"))
        #expect(image.png == Data("png-main".utf8))
        #expect(await code {
            _ = try await service.frameImage(SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "id-cover"))
        } == .notFound)
        #expect(await code {
            _ = try await service.frameImage(SimulatorFrameImageParams(sessionID: session, udid: Self.other, frameID: "id-main"))
        } == .notFound)
        try await service.detach(device)
        #expect(await code {
            _ = try await service.frameImage(SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "id-main"))
        } == .notFound)
    }

    @Test func theHandlerRoutesFrameImage() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let (service, _) = make(StubWorker(capabilities: Self.screens), chrome: StubChrome(), types: [(Self.udid, Self.phoneType)])
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals,
                                     hostID: ManagerFixture.host, gate: .test, simulators: service)
        _ = try await service.attach(device, holder: UUID(), wantsRing: false)
        _ = try await service.list()
        let known = SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "id-main")
        #expect(await handler.handle(.simulatorFrameImage(known), connection: UUID(), isRemote: false)
            == .simulatorFrameImage(SimulatorFrameImage(png: Data("png-main".utf8))))
        let stale = SimulatorFrameImageParams(sessionID: session, udid: Self.udid, frameID: "gone")
        guard case .failure(let error) = await handler.handle(.simulatorFrameImage(stale), connection: UUID(), isRemote: false) else {
            Issue.record("a stale frame id was served"); return
        }
        #expect(error.code == .notFound)
        #expect(Request.simulatorFrameImage(known).simulatorSessionID == session)
    }
}
