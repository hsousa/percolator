import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// Opens once; every wait before or after returns then.
private actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters.removeAll()
    }
}

/// A device that answers from fixed values and records what it was asked.
@MainActor private final class FakeDevice: SimulatorDeviceControl {
    var calls: [String] = []
    var shot = SimulatorScreenshot(png: Data([1]), attachmentID: nil)
    var attachedShot: SimulatorScreenshot?
    var failure: (any Error)?
    /// Attach captures wait for it.
    var attachGate: Gate?

    func boot(udid: String) async throws { try record("boot \(udid)") }
    func shutdown() async throws { try record("shutdown") }
    func erase() async throws { try record("erase") }
    func rotate() async throws { try record("rotate") }
    func fold(angle: Double) async throws { try record("fold \(angle)") }
    func press(_ button: SimulatorButton) async throws { try record("press \(button.rawValue)") }
    func set(_ setting: SimulatorSetting, value: String) async throws { try record("set \(setting.rawValue) \(value)") }
    func recover() async throws { try record("recover") }

    func screenshot(attachTo agent: AgentID?) async throws -> SimulatorScreenshot {
        try record("screenshot \(agent?.description ?? "nil")")
        guard agent != nil else { return shot }
        await attachGate?.wait()
        return attachedShot ?? shot
    }

    private func record(_ call: String) throws {
        calls.append(call)
        if let failure { throw failure }
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorTabControllerTests {
    static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let agent = AgentID(host: host, local: "a")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([7])), name: "Simulator.png", kind: .image, mimeType: "image/png", size: 10)

    /// Sessions with no connection (they never attach); `made` records each key made with whether `watch` was held then.
    private final class Made {
        var keys: [SimulatorKey] = []
        var watchHeldAtMake: [Bool] = []
    }

    private func registry(made: Made = Made(), watch: SimulatorKey? = nil) -> SimulatorSessionRegistry {
        var registry: SimulatorSessionRegistry?
        let made = made
        let built = SimulatorSessionRegistry { key in
            made.keys.append(key)
            made.watchHeldAtMake.append(watch.flatMap { registry?.existing($0) } != nil)
            return SimulatorSession(key: key, source: { nil })
        }
        registry = built
        return built
    }

    private struct Recorded {
        var devices: [String] = []
        var attached: [(AttachmentInfo, AgentID)] = []
        var reports: [String] = []
    }

    private final class Box {
        var value = Recorded()
        var coreAgent: AgentID? = AgentID(host: HostID(rawValue: "h"), local: "a")
        var attachNotice: String?
    }

    private func controller(
        registry: SimulatorSessionRegistry? = nil, isLocal: Bool = true, box: Box = Box(), device: FakeDevice = FakeDevice(),
        screenshots: SimulatorScreenshotActions = SimulatorScreenshotActions(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
    ) -> SimulatorTabController {
        let hooks = SimulatorTabController.Hooks(
            setDevice: { box.value.devices.append($0) },
            coreAgent: { box.coreAgent },
            attach: { info, agent in
                box.value.attached.append((info, agent))
                return box.attachNotice
            },
            report: { box.value.reports.append($0) }
        )
        return SimulatorTabController(
            sessionID: Self.session, isLocal: isLocal, registry: registry ?? self.registry(), source: { nil }, hooks: hooks,
            screenshots: screenshots, control: { _ in device }, now: { Date(timeIntervalSince1970: 1_800_000_000) }, sleep: sleep)
    }

    private func key(_ udid: String?) -> SimulatorKey { SimulatorKey(session: Self.session, udid: udid) }

    private func pasteboard() -> NSPasteboard { NSPasteboard(name: .init("percolator-test-\(UUID())")) }

    // MARK: Lease

    @Test func showingHoldsTheDeviceAndHidingReleasesIt() {
        let registry = registry()
        let tab = controller(registry: registry)
        tab.show(udid: "A")
        #expect(registry.existing(key("A")) != nil)
        #expect(tab.heldKey == key("A"))
        #expect(tab.stream != nil)
        // Tab closed (or removed while attached): the view disappears, the only hold goes and the session stops.
        tab.hide()
        #expect(registry.existing(key("A")) == nil)
        #expect(tab.heldKey == nil)
        #expect(tab.stream == nil)
    }

    @Test func switchingDeviceReleasesTheOldKeyBeforeTakingTheNew() {
        let made = Made()
        let registry = registry(made: made, watch: key("A"))
        let tab = controller(registry: registry)
        tab.show(udid: "A")
        tab.show(udid: "B")
        #expect(made.keys == [key("A"), key("B")])
        #expect(made.watchHeldAtMake == [false, false])
        #expect(registry.existing(key("A")) == nil)
        #expect(registry.existing(key("B")) != nil)
        tab.hide()
    }

    @Test func showingTheSameDeviceAgainTakesNoSecondHold() {
        let made = Made()
        let registry = registry(made: made)
        let tab = controller(registry: registry)
        tab.show(udid: "A")
        tab.show(udid: "A")
        tab.hide()
        #expect(made.keys == [key("A")])
        #expect(registry.existing(key("A")) == nil)
    }

    @Test func twoViewsShareOneSessionUntilTheLastLeaves() {
        let registry = registry()
        let first = controller(registry: registry)
        let second = controller(registry: registry)
        first.show(udid: "A")
        second.show(udid: "A")
        #expect(first.lease?.session === second.lease?.session)
        first.hide()
        #expect(registry.existing(key("A")) != nil)
        second.hide()
        #expect(registry.existing(key("A")) == nil)
    }

    @Test func onlyARemoteHostDecodesALane() {
        let local = controller(isLocal: true)
        local.show(udid: "A")
        #expect(local.decoder == nil)
        local.hide()
        let remote = controller(isLocal: false)
        remote.show(udid: "A")
        #expect(remote.decoder != nil)
        remote.hide()
        #expect(remote.decoder == nil)
    }

    // MARK: Device actions

    @Test func actionsGoToTheDeviceAndRefusalsToTheWindowsAlert() async {
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device)
        tab.show(udid: "A")
        let actions = tab.actions
        actions.press(.home)
        actions.rotate()
        actions.control(.locationSet, "1.5,2.5")
        actions.control(.locationClear, "")
        #expect(await HostScopeFixtures.eventually { device.calls.count == 4 })
        #expect(Set(device.calls) == ["press home", "rotate", "set locationSet 1.5,2.5", "set locationClear "])
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "No simulators here")
        actions.shutDown()
        #expect(await HostScopeFixtures.eventually { box.value.reports.count == 1 })
        tab.hide()
    }

    @Test func foldForwardsTheAngle() async {
        let device = FakeDevice()
        let tab = controller(device: device)
        tab.show(udid: "A")
        tab.actions.fold(90)
        #expect(await HostScopeFixtures.eventually { device.calls.contains("fold 90.0") })
        tab.hide()
    }

    @Test func foldRefusalReachesTheAlert() async {
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device)
        tab.show(udid: "A")
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "This simulator can't be folded")
        tab.actions.fold(0)
        #expect(await HostScopeFixtures.eventually { box.value.reports.count == 1 })
        #expect(box.value.reports.first?.contains("folded") == true)
        tab.hide()
    }

    @Test func foldWithoutALeaseDoesNothing() {
        let device = FakeDevice()
        let tab = controller(device: device)
        tab.actions.fold(90)
        #expect(device.calls.isEmpty)
    }

    @Test func pickSelectsOrBootsThenSelects() async {
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device)
        tab.show(udid: nil)
        tab.actions.pick(.select("A"))
        #expect(await HostScopeFixtures.eventually { box.value.devices == ["A"] })
        tab.actions.pick(.bootAndSelect("B"))
        #expect(await HostScopeFixtures.eventually { box.value.devices == ["A", "B"] })
        #expect(device.calls == ["boot B"])
        // A refused boot selects nothing and says why.
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "No")
        tab.actions.pick(.bootAndSelect("C"))
        #expect(await HostScopeFixtures.eventually { box.value.reports.count == 1 })
        #expect(box.value.devices == ["A", "B"])
        tab.hide()
    }

    @Test func nothingRunsWithoutAHold() {
        let device = FakeDevice()
        let tab = controller(device: device)
        tab.actions.rotate()
        tab.screenshot(optionDown: false)
        #expect(device.calls.isEmpty)
    }

    // MARK: Screenshots

    @Test func aScreenshotIsCopiedAndToasted() async {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        let device = FakeDevice()
        device.shot = SimulatorScreenshot(png: Data([1, 2]), attachmentID: nil)
        let tab = controller(device: device, screenshots: SimulatorScreenshotActions(pasteboard: board))
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        #expect(device.calls == ["screenshot nil"])
        #expect(board.data(forType: .png) == Data([1, 2]))
        #expect(tab.toast.toast?.png == Data([1, 2]))
        #expect(tab.toast.toast?.savedURL == nil)
        #expect(tab.flashes == 1)
    }

    @Test func optionClickSavesToTheDesktop() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-desktop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = pasteboard()
        defer { board.releaseGlobally() }
        let device = FakeDevice()
        let tab = controller(device: device, screenshots: SimulatorScreenshotActions(pasteboard: board, desktop: { folder }))
        await tab.takeScreenshot(device, trigger: .saveToFile)
        let saved = try #require(tab.toast.toast?.savedURL)
        #expect(saved.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(try Data(contentsOf: saved) == device.shot.png)
    }

    @Test func aFailedSaveShowsInTheAlertAndNoToast() async {
        let box = Box()
        let device = FakeDevice()
        let missing = FileManager.default.temporaryDirectory.appending(path: "percolator-missing-\(UUID().uuidString)/Desktop")
        let board = pasteboard()
        defer { board.releaseGlobally() }
        let tab = controller(box: box, device: device, screenshots: SimulatorScreenshotActions(pasteboard: board, desktop: { missing }))
        await tab.takeScreenshot(device, trigger: .saveToFile)
        #expect(box.value.reports.count == 1)
        #expect(tab.toast.toast == nil)
        #expect(tab.flashes == 0)
    }

    @Test func aFailedCaptureShowsInTheAlert() async {
        let box = Box()
        let device = FakeDevice()
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "Gone")
        let tab = controller(box: box, device: device)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        #expect(box.value.reports.count == 1)
        #expect(tab.toast.toast == nil)
    }

    // MARK: Attach

    private func toasted(_ box: Box, _ device: FakeDevice,
                         sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) })
        async -> (SimulatorTabController, NSPasteboard) {
        let board = pasteboard()
        let tab = controller(box: box, device: device, screenshots: SimulatorScreenshotActions(pasteboard: board), sleep: sleep)
        tab.show(udid: "A")
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        return (tab, board)
    }

    @Test func attachTakesAFreshCaptureForTheCoreAgentIntoTheDraft() async {
        let box = Box()
        let device = FakeDevice()
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, board) = await toasted(box, device)
        defer { board.releaseGlobally() }
        await tab.attach()
        #expect(device.calls == ["screenshot nil", "screenshot \(Self.agent.description)"])
        #expect(box.value.attached.map(\.0) == [Self.info])
        #expect(box.value.attached.map(\.1) == [Self.agent])
        #expect(tab.toast.toast?.attach == .attached)
        #expect(tab.toast.toast?.png == Data([5]))
        tab.hide()
    }

    @Test func attachWithoutAnAgentFailsInTheToast() async {
        let box = Box()
        box.coreAgent = nil
        let device = FakeDevice()
        let (tab, board) = await toasted(box, device)
        defer { board.releaseGlobally() }
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("This session has no agent"))
        #expect(device.calls == ["screenshot nil"])
        #expect(box.value.attached.isEmpty)
        tab.hide()
    }

    @Test func aDraftRefusalOrAnUncommittedCaptureFailsInTheToast() async {
        let box = Box()
        box.attachNotice = "Too many attachments"
        let device = FakeDevice()
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, board) = await toasted(box, device)
        defer { board.releaseGlobally() }
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("Too many attachments"))
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: nil)
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("The screenshot couldn't be attached"))
        tab.hide()
    }

    // MARK: Toast lifetime

    @Test func theToastClosesOnItsOwn() async {
        let (tab, board) = await toasted(Box(), FakeDevice(), sleep: { _ in })
        defer { board.releaseGlobally() }
        #expect(await HostScopeFixtures.eventually { tab.toast.toast == nil })
        tab.hide()
    }

    @Test func theToastStaysWhileAnAttachRuns() async {
        let timer = Gate()
        let device = FakeDevice()
        let attachGate = Gate()
        device.attachGate = attachGate
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, board) = await toasted(Box(), device, sleep: { _ in await timer.wait() })
        defer { board.releaseGlobally() }
        let attaching = Task { await tab.attach() }
        #expect(await HostScopeFixtures.eventually { tab.toast.toast?.attach == .attaching })
        await timer.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(tab.toast.toast != nil)
        await attachGate.open()
        await attaching.value
        // The attach's end restarts the timer, which (open now) closes it.
        #expect(await HostScopeFixtures.eventually { tab.toast.toast == nil })
        tab.hide()
    }

    // MARK: Device frame (#351)

    /// The surface's toggle reaches the window's scene state (no daemon request), which keeps it across a restore.
    @Test func theFrameToggleIsKeptInTheWindowsSceneState() throws {
        let scene = SceneModel()
        #expect(scene.state.simulatorShowsFrame, "on by default")
        let hooks = SimulatorTabController.Hooks(
            setDevice: { _ in }, coreAgent: { nil }, attach: { _, _ in nil }, report: { _ in },
            setShowsFrame: { scene.setSimulatorShowsFrame($0) })
        let device = FakeDevice()
        let tab = SimulatorTabController(sessionID: Self.session, isLocal: true, registry: registry(), source: { nil },
                                         hooks: hooks, control: { _ in device })
        tab.show(udid: "A")
        tab.actions.setShowsFrame(false)
        #expect(!scene.state.simulatorShowsFrame)
        let restored = try JSONDecoder().decode(ClientSceneState.self, from: JSONEncoder().encode(scene.state))
        #expect(!restored.simulatorShowsFrame)
        tab.actions.setShowsFrame(true)
        #expect(scene.state.simulatorShowsFrame)
        tab.hide()
    }

    /// No lease (hidden tab): no frame image, nothing asked.
    @Test func aHiddenTabHasNoFrameImage() async {
        let tab = controller()
        let frame = SimulatorFrame(id: "f", screen: .main, imageWidth: 10, imageHeight: 20,
                                   screenRect: .init(x: 1, y: 1, width: 8, height: 18), screenCornerRadius: 2)
        #expect(await tab.frameImage(for: frame) == nil)
    }
}
