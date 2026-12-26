import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import PercolatorUI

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

/// The platform's screenshot actions, recorded: copies, Desktop saves (into `desktop`, nil = fails), Save… (`choose`
/// picks the file, the PNG is written there), reveals.
@MainActor private final class FakeScreenshots: SimulatorScreenshotPlatform {
    var copied: [Data] = []
    var desktop: URL?
    var choose: @MainActor () async -> URL? = { nil }
    var revealed: [URL] = []

    func copy(_ png: Data) { copied.append(png) }

    func saveDirectly(_ png: Data, now: Date) throws -> URL {
        guard let desktop else { throw CocoaError(.fileNoSuchFile) }
        let url = desktop.appending(path: SimulatorScreenshotFlow.fileName(at: now))
        try png.write(to: url, options: .withoutOverwriting)
        return url
    }

    func saver() -> SimulatorScreenshotSaver {
        { [self] png, _ in
            guard let url = await choose() else { return nil }
            try png.write(to: url, options: .atomic)
            return url
        }
    }

    func reveal(_ url: URL) { revealed.append(url) }

    func withDesktop(_ url: URL) -> Self {
        desktop = url
        return self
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
    /// What `fullScreenshot` answers, how often it was asked, and what makes it fail or wait.
    var fullBytes = Data()
    var fullCalls = 0
    var fullFailure: (any Error)?
    var fullGate: Gate?

    func fullScreenshot(_ full: SimulatorFullCapture) async throws -> Data {
        fullCalls += 1
        await fullGate?.wait()
        if let fullFailure { throw fullFailure }
        return fullBytes
    }

    func boot(udid: String) async throws { try record("boot \(udid)") }
    func shutdown() async throws { try record("shutdown") }
    func erase() async throws { try record("erase") }
    func setSound(on: Bool) async throws { try record("sound \(on)") }
    func rotate() async throws { try record("rotate") }
    func fold(angle: Double) async throws { try record("fold \(angle)") }
    func press(_ button: SimulatorButton) async throws { try record("press \(button.rawValue)") }
    func set(_ setting: SimulatorSetting, value: String) async throws { try record("set \(setting.rawValue) \(value)") }
    func recover() async throws { try record("recover") }

    func screenshot(attachTo agent: AgentID?, imageSize: ImageSizePreset?) async throws -> SimulatorScreenshot {
        try record("screenshot \(agent?.description ?? "nil")" + (imageSize.map { " \($0.rawValue)" } ?? ""))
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
        var stored: [StoredAttachment] = []
        var reports: [String] = []
        var revealed: [AgentID] = []
    }

    private final class Box {
        var value = Recorded()
        var coreAgent: AgentID? = AgentID(host: HostID(rawValue: "h"), local: "a")
        var attachNotice: String?
        var imageSize: ImageSizePreset?
    }

    private func controller(
        registry: SimulatorSessionRegistry? = nil, isLocal: Bool = true, box: Box = Box(), device: FakeDevice = FakeDevice(),
        screenshots: FakeScreenshots = FakeScreenshots(),
        readFile: @escaping @Sendable (URL, Int) async throws -> Data = { url, _ in try Data(contentsOf: url) },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) }
    ) -> SimulatorTabController {
        let hooks = SimulatorTabController.Hooks(
            setDevice: { box.value.devices.append($0) },
            coreAgent: { box.coreAgent },
            attach: { stored, agent in
                box.value.attached.append((stored.info, agent))
                box.value.stored.append(stored)
                return box.attachNotice
            },
            imageSize: { _ in box.imageSize },
            report: { box.value.reports.append($0) },
            reveal: { box.value.revealed.append($0) }
        )
        return SimulatorTabController(
            sessionID: Self.session, isLocal: isLocal, registry: registry ?? self.registry(), source: { nil }, hooks: hooks,
            screenshots: screenshots, control: { _ in device }, readFile: readFile,
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, sleep: sleep)
    }

    private func key(_ udid: String?) -> SimulatorKey { SimulatorKey(session: Self.session, udid: udid) }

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

    // MARK: Places (#1266: the pane and its full-screen cover)

    /// Entering full screen covers the pane (it disappears) and leaving shows it again: one stream all along.
    @Test func fullScreenOverThePaneKeepsTheSameStream() async {
        let made = Made()
        let registry = registry(made: made)
        let tab = controller(registry: registry)
        tab.appear(.pane, udid: "A", live: true)
        let stream = tab.stream
        #expect(stream != nil)
        tab.appear(.fullScreen, udid: "A", live: true)
        tab.disappear(.pane)
        #expect(tab.stream === stream)
        #expect(tab.heldKey == key("A"))
        tab.appear(.pane, udid: "A", live: true)
        tab.disappear(.fullScreen)
        #expect(tab.stream === stream)
        #expect(made.keys == [key("A")])
        tab.disappear(.pane)
        #expect(await waitFor { tab.heldKey == nil })
        #expect(registry.existing(key("A")) == nil)
    }

    /// The cover's disappear may come before the pane's appear (both in one turn): the hold waits a turn before it goes.
    @Test func aPlaceLeavingJustBeforeAnotherAppearsKeepsTheStream() async {
        let made = Made()
        let tab = controller(registry: registry(made: made))
        tab.appear(.fullScreen, udid: "A", live: true)
        let stream = tab.stream
        tab.disappear(.fullScreen)
        tab.appear(.pane, udid: "A", live: true)
        #expect(await staysFalse(for: .milliseconds(100)) { tab.stream !== stream })
        #expect(made.keys == [key("A")])
        tab.disappear(.pane)
        #expect(await waitFor { tab.heldKey == nil })
    }

    /// The tab closed under its cover: both places go, the hold goes; shown again later, a new stream.
    @Test func leavingBothPlacesReleasesTheHold() async {
        let tab = controller()
        tab.appear(.pane, udid: "A", live: true)
        let stream = tab.stream
        tab.appear(.fullScreen, udid: "A", live: true)
        tab.disappear(.pane)
        tab.disappear(.fullScreen)
        #expect(await waitFor { tab.stream == nil }, "neither place shows it: released")
        tab.appear(.pane, udid: "A", live: true)
        #expect(tab.stream !== stream)
        tab.disappear(.pane)
    }

    /// The grace ending stops the video wherever it shows; coming back resumes it only where a place still shows it.
    @Test func graceStopsAndResumesOnlyWhileAPlaceShowsIt() {
        let tab = controller()
        tab.appear(.fullScreen, udid: "A", live: true)
        tab.update(udid: "A", live: false)
        #expect(tab.heldKey == nil)
        tab.update(udid: "A", live: true)
        #expect(tab.heldKey == key("A"))
        tab.disappear(.fullScreen)
        tab.update(udid: "A", live: true)
        #expect(tab.heldKey == nil, "no place: nothing held")
        tab.appear(.pane, udid: "A", live: false)
        #expect(tab.heldKey == nil, "not live: nothing held yet")
        tab.update(udid: "B", live: true)
        #expect(tab.heldKey == key("B"))
        tab.disappear(.pane)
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
        #expect(await HostFixtures.eventually { device.calls.count == 4 })
        #expect(Set(device.calls) == ["press home", "rotate", "set locationSet 1.5,2.5", "set locationClear "])
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "No simulators here")
        actions.shutDown()
        #expect(await HostFixtures.eventually { box.value.reports.count == 1 })
        tab.hide()
    }

    @Test func foldForwardsTheAngle() async {
        let device = FakeDevice()
        let tab = controller(device: device)
        tab.show(udid: "A")
        tab.actions.fold(90)
        #expect(await HostFixtures.eventually { device.calls.contains("fold 90.0") })
        tab.hide()
    }

    @Test func foldRefusalReachesTheAlert() async {
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device)
        tab.show(udid: "A")
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "This simulator can't be folded")
        tab.actions.fold(0)
        #expect(await HostFixtures.eventually { box.value.reports.count == 1 })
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
        #expect(await HostFixtures.eventually { box.value.devices == ["A"] })
        tab.actions.pick(.bootAndSelect("B"))
        #expect(await HostFixtures.eventually { box.value.devices == ["A", "B"] })
        #expect(device.calls == ["boot B"])
        // A refused boot selects nothing and says why.
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "No")
        tab.actions.pick(.bootAndSelect("C"))
        #expect(await HostFixtures.eventually { box.value.reports.count == 1 })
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
        let board = FakeScreenshots()
        let device = FakeDevice()
        device.shot = SimulatorScreenshot(png: Data([1, 2]), attachmentID: nil)
        let tab = controller(device: device, screenshots: board)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        #expect(device.calls == ["screenshot nil"])
        #expect(board.copied.last == Data([1, 2]))
        #expect(tab.toast.toast?.png == Data([1, 2]))
        #expect(tab.toast.toast?.savedURL == nil)
        #expect(tab.flashes == 1)
    }

    @Test func optionClickSavesToTheDesktop() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-desktop-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let board = FakeScreenshots()
        let device = FakeDevice()
        let tab = controller(device: device, screenshots: board.withDesktop(folder))
        await tab.takeScreenshot(device, trigger: .saveToFile)
        let saved = try #require(tab.toast.toast?.savedURL)
        #expect(saved.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(try Data(contentsOf: saved) == device.shot.png)
    }

    @Test func aFailedSaveShowsInTheAlertAndNoToast() async {
        let box = Box()
        let device = FakeDevice()
        let missing = FileManager.default.temporaryDirectory.appending(path: "percolator-missing-\(UUID().uuidString)/Desktop")
        let board = FakeScreenshots()
        let tab = controller(box: box, device: device, screenshots: board.withDesktop(missing))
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

    // MARK: Save… (#392)

    /// The chooser runs once; the chosen file holds the toast's PNG and the toast names it.
    @Test func saveFromTheToastWritesAndConfirmsTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "picked.png")
        let screenshots = FakeScreenshots()
        var asked = 0
        screenshots.choose = {
            asked += 1
            return target
        }
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device, screenshots: screenshots)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.save()
        #expect(asked == 1)
        #expect(tab.toast.toast?.savedURL == target)
        #expect(try Data(contentsOf: target) == device.shot.png)
        #expect(box.value.reports.isEmpty)
    }

    /// The click takes the toast it was on and holds it: a lifetime ending while the panel is up closes nothing, and a
    /// screenshot replacing the toast after the click doesn't change what gets written.
    @Test func saveTakesTheClickedToastAndHoldsItWhileThePanelIsUp() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = folder.appending(path: "picked.png")
        let timer = Gate()
        let panel = Gate()
        var asked = 0
        let screenshots = FakeScreenshots()
        screenshots.choose = {
            asked += 1
            await panel.wait()
            return target
        }
        let device = FakeDevice()
        device.shot = SimulatorScreenshot(png: Data([1, 2]), attachmentID: nil)
        let tab = controller(device: device, screenshots: screenshots, sleep: { _ in await timer.wait() })
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        let clicked = try #require(tab.toast.toast?.id)
        tab.saveWithPanel()
        await timer.open()
        #expect(await HostFixtures.eventually { asked == 1 })
        #expect(await staysFalse(for: .milliseconds(50)) { tab.toast.toast?.id != clicked }, "the lifetime ended while the panel was up")
        await panel.open()
        #expect(await HostFixtures.eventually { (try? Data(contentsOf: target)) == Data([1, 2]) })
        try FileManager.default.removeItem(at: target)

        // A new toast right after the click (before any await): the clicked one's bytes are written. (The open timer
        // closes a toast at its first suspension: no await between the capture and the click.)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        tab.saveWithPanel()
        tab.toast.show(png: Data([9]), full: nil)
        #expect(await HostFixtures.eventually { (try? Data(contentsOf: target)) == Data([1, 2]) })
        tab.hide()
    }

    @Test func aCancelledSaveLeavesTheToastUnsaved() async {
        let screenshots = FakeScreenshots()
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device, screenshots: screenshots)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.save()
        #expect(tab.toast.toast != nil)
        #expect(tab.toast.toast?.savedURL == nil)
        #expect(box.value.reports.isEmpty)
    }

    /// iOS (#294): the share sheet keeps no file of ours, so the toast stays unsaved and offers no reveal.
    @Test func aChooserThatKeepsNoFileLeavesNothingToReveal() async {
        let screenshots = FakeScreenshots()
        var asked = 0
        screenshots.choose = {
            asked += 1
            return nil
        }
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device, screenshots: screenshots)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.save()
        #expect(asked == 1)
        #expect(tab.toast.toast?.savedURL == nil)
        #expect(!SimulatorScreenshotFlow.canReveal(saved: tab.toast.toast?.savedURL))
        tab.reveal()
        #expect(screenshots.revealed.isEmpty)
        #expect(box.value.reports.isEmpty)
    }

    /// Reveal goes to the platform with the saved file.
    @Test func revealShowsTheSavedFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "percolator-save-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let screenshots = FakeScreenshots()
        let target = folder.appending(path: "picked.png")
        screenshots.choose = { target }
        let device = FakeDevice()
        let tab = controller(device: device, screenshots: screenshots)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.save()
        tab.reveal()
        #expect(screenshots.revealed == [target])
    }

    /// A remote host never reads a local file, whatever path it announced: the default read always fails, so it fetches.
    @Test func theDefaultReadNeverReadsAFile() async {
        let device = FakeDevice()
        device.shot = SimulatorScreenshot(
            png: Self.inline, attachmentID: nil, full: SimulatorFullCapture(id: "f", size: 100, path: Self.fullPath))
        device.fullBytes = Self.png(100)
        let tab = SimulatorTabController(
            sessionID: Self.session, isLocal: true, registry: registry(), source: { nil },
            hooks: .init(setDevice: { _ in }, coreAgent: { nil }, attach: { _, _ in nil }, report: { _ in }),
            screenshots: FakeScreenshots(), control: { _ in device })
        tab.show(udid: "A")
        defer { tab.hide() }
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.applyFullResolution(true)
        #expect(device.fullCalls == 1)
        #expect(tab.toast.toast?.fullPNG == Self.png(100))
    }

    @Test func aFailedSaveFromTheToastShowsInTheAlert() async {
        let screenshots = FakeScreenshots()
        let missing = FileManager.default.temporaryDirectory.appending(path: "percolator-missing-\(UUID().uuidString)/x.png")
        screenshots.choose = { missing }
        let box = Box()
        let device = FakeDevice()
        let tab = controller(box: box, device: device, screenshots: screenshots)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.save()
        #expect(box.value.reports.count == 1)
        #expect(tab.toast.toast?.savedURL == nil)
    }

    // MARK: Attach

    private func toasted(_ box: Box, _ device: FakeDevice,
                         sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in try await Task.sleep(for: .seconds(3600)) })
        async -> (SimulatorTabController, FakeScreenshots) {
        let board = FakeScreenshots()
        let tab = controller(box: box, device: device, screenshots: board, sleep: sleep)
        tab.show(udid: "A")
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        return (tab, board)
    }

    /// The surface's buttons (fire-and-forget) run the same work: Screenshot copies and toasts, Attach attaches, the
    /// full-resolution toggle starts its fetch.
    @Test func theSurfaceActionsRunTheirWork() async {
        let box = Box()
        let device = FakeDevice()
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        device.shot = SimulatorScreenshot(png: Data([1]), attachmentID: nil, full: SimulatorFullCapture(id: "f", size: 100, path: ""))
        device.fullBytes = Self.png(100)
        let board = FakeScreenshots()
        let tab = controller(isLocal: false, box: box, device: device, screenshots: board)
        tab.show(udid: "A")
        tab.actions.screenshot(false)
        #expect(await HostFixtures.eventually { tab.toast.toast != nil })
        #expect(board.copied == [Data([1])])
        tab.actions.toastFullResolution(true)
        #expect(await HostFixtures.eventually { tab.toast.toast?.useFull == true })
        tab.actions.toastAttach()
        #expect(await HostFixtures.eventually { tab.toast.toast?.attach == .attached })
        tab.hide()
    }

    /// A capture that fails while attaching says why on the toast; nothing reaches the draft.
    @Test func aFailedAttachCaptureShowsWhyOnTheToast() async {
        let box = Box()
        let device = FakeDevice()
        let (tab, _) = await toasted(box, device)
        device.failure = ProtocolError(code: .simulatorUnavailable, message: "Gone")
        await tab.attach()
        guard case .failed(let text)? = tab.toast.toast?.attach else {
            Issue.record("expected a failure, got \(String(describing: tab.toast.toast?.attach))")
            return
        }
        #expect(!text.isEmpty)
        #expect(box.value.attached.isEmpty)
        tab.hide()
    }

    @Test func attachTakesAFreshCaptureForTheCoreAgentIntoTheDraft() async {
        let box = Box()
        let device = FakeDevice()
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, _) = await toasted(box, device)
        await tab.attach()
        #expect(device.calls == ["screenshot nil", "screenshot \(Self.agent.description)"])
        #expect(box.value.attached.map(\.0) == [Self.info])
        #expect(box.value.attached.map(\.1) == [Self.agent])
        #expect(tab.toast.toast?.attach == .attached)
        #expect(tab.toast.toast?.png == Data([5]))
        #expect(box.value.revealed == [Self.agent])   // #394: the agent tab shows the new chip
        tab.hide()
    }

    /// #271: the size goes with the capture request; the resized attachment joins the draft with its full-size source.
    @Test func attachAsksForTheSizeAndHandsTheSourceToTheDraft() async {
        let box = Box()
        box.imageSize = .small
        let device = FakeDevice()
        let source = AttachmentInfo(id: AttachmentID(hashing: Data("full".utf8)), name: "s.png", kind: .image, mimeType: "image/png", size: 9)
        device.attachedShot = SimulatorScreenshot(
            png: Data([5]), attachmentID: Self.info.id, attachment: Self.info, attachmentSource: source)
        let (tab, _) = await toasted(box, device)
        await tab.attach()
        #expect(device.calls == ["screenshot nil", "screenshot \(Self.agent.description) small"])
        #expect(box.value.stored == [StoredAttachment(info: Self.info, source: source.id, imageSize: .small)])
        // A daemon that sent no source (older): the item has no size to change.
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        await tab.attach()
        #expect(box.value.stored.last == StoredAttachment(info: Self.info))
        tab.hide()
    }

    @Test func attachWithoutAnAgentFailsInTheToast() async {
        let box = Box()
        box.coreAgent = nil
        let device = FakeDevice()
        let (tab, _) = await toasted(box, device)
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("This session has no agent"))
        #expect(device.calls == ["screenshot nil"])
        #expect(box.value.attached.isEmpty)
        #expect(box.value.revealed.isEmpty)
        tab.hide()
    }

    @Test func aDraftRefusalOrAnUncommittedCaptureFailsInTheToast() async {
        let box = Box()
        box.attachNotice = "Too many attachments"
        let device = FakeDevice()
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, _) = await toasted(box, device)
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("Too many attachments"))
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: nil)
        await tab.attach()
        #expect(tab.toast.toast?.attach == .failed("The screenshot couldn't be attached"))
        #expect(box.value.revealed.isEmpty)   // nothing landed: the window's tabs stay as they are
        tab.hide()
    }

    // MARK: Toast lifetime

    @Test func theToastClosesOnItsOwn() async {
        let (tab, _) = await toasted(Box(), FakeDevice(), sleep: { _ in })
        #expect(await HostFixtures.eventually { tab.toast.toast == nil })
        tab.hide()
    }

    @Test func theToastStaysWhileAnAttachRuns() async {
        let timer = Gate()
        let device = FakeDevice()
        let attachGate = Gate()
        device.attachGate = attachGate
        device.attachedShot = SimulatorScreenshot(png: Data([5]), attachmentID: Self.info.id, attachment: Self.info)
        let (tab, _) = await toasted(Box(), device, sleep: { _ in await timer.wait() })
        let attaching = Task { await tab.attach() }
        #expect(await HostFixtures.eventually { tab.toast.toast?.attach == .attaching })
        await timer.open()
        #expect(await staysFalse(for: .milliseconds(50)) { tab.toast.toast == nil })
        await attachGate.open()
        await attaching.value
        // The attach's end restarts the timer, which (open now) closes it.
        #expect(await HostFixtures.eventually { tab.toast.toast == nil })
        tab.hide()
    }

    // MARK: Device frame (#351)

    /// The surface's toggle reaches the host's hook (the window's scene state; no daemon request).
    @Test func theFrameToggleReachesTheHostsHook() {
        var shown: [Bool] = []
        let hooks = SimulatorTabController.Hooks(
            setDevice: { _ in }, coreAgent: { nil }, attach: { _, _ in nil }, report: { _ in },
            setShowsFrame: { shown.append($0) })
        let device = FakeDevice()
        let tab = SimulatorTabController(sessionID: Self.session, isLocal: true, registry: registry(), source: { nil },
                                         hooks: hooks, screenshots: FakeScreenshots(), control: { _ in device })
        tab.show(udid: "A")
        tab.actions.setShowsFrame(false)
        tab.actions.setShowsFrame(true)
        #expect(shown == [false, true])
        tab.hide()
    }

    /// No lease (hidden tab): no frame image, nothing asked.
    @Test func aHiddenTabHasNoFrameImage() async {
        let tab = controller()
        let frame = SimulatorFrame(id: "f", screen: .main, imageWidth: 10, imageHeight: 20,
                                   screenRect: .init(x: 1, y: 1, width: 8, height: 18), screenCornerRadius: 2)
        #expect(await tab.frameImage(for: frame) == nil)
    }

    // MARK: Full resolution (#312)

    private static let inline = Data([1, 2])
    private static let fullPath = "/tmp/x/f.png"

    /// A PNG-signed blob of `count` bytes.
    private static func png(_ count: Int) -> Data {
        Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: count - 8)
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var result: Result<Data, any Error> = .success(Data())
        var gate: Gate?
        var read: [String] { lock.withLock { paths } }
        func record(_ url: URL) { lock.withLock { paths.append(url.path) } }
    }

    private struct Rig {
        var tab: SimulatorTabController
        var device: FakeDevice
        var board: FakeScreenshots
        var reads: Reads
        var box: Box
    }

    /// A toast on a downscaled capture (`full` of `size` bytes), the clipboard holding the inline PNG.
    private func fullRig(isLocal: Bool = true, size: Int = 100, hasFull: Bool = true, path: String = SimulatorTabControllerTests.fullPath,
                         box: Box = Box()) async -> Rig {
        let device = FakeDevice()
        device.shot = SimulatorScreenshot(
            png: Self.inline, attachmentID: nil, full: hasFull ? SimulatorFullCapture(id: "f", size: size, path: path) : nil)
        device.fullBytes = Self.png(size)
        let reads = Reads()
        reads.result = .success(Self.png(size))
        let board = FakeScreenshots()
        let tab = controller(
            isLocal: isLocal, box: box, device: device, screenshots: board,
            readFile: { url, _ in
                reads.record(url)
                await reads.gate?.wait()
                return try reads.result.get()
            })
        tab.show(udid: "A")
        await tab.takeScreenshot(device, trigger: .copyAndToast)
        return Rig(tab: tab, device: device, board: board, reads: reads, box: box)
    }

    @Test func aDownscaledScreenshotKeepsItsFullCaptureAndCopiesInline() async {
        let rig = await fullRig()
        defer { rig.tab.hide() }
        #expect(rig.tab.toast.toast?.full == SimulatorFullCapture(id: "f", size: 100, path: Self.fullPath))
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.board.copied.last == Self.inline)
    }

    @Test func onThisMacTheFullFileIsReadFromItsPath() async {
        let rig = await fullRig(isLocal: true)
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        #expect(rig.reads.read == [Self.fullPath])
        #expect(rig.device.fullCalls == 0)
        #expect(rig.board.copied.last == Self.png(100))
        #expect(rig.tab.toast.toast?.useFull == true)
        #expect(rig.tab.toast.toast?.fullState == .idle)
        #expect(rig.tab.toast.toast?.savePNG == Self.png(100))
    }

    @Test func anEmptyPathOnThisMacFallsBackToOneFetch() async {
        let rig = await fullRig(isLocal: true, path: "")
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        #expect(rig.reads.read.isEmpty)
        #expect(rig.device.fullCalls == 1)
        #expect(rig.board.copied.last == Self.png(100))
        #expect(rig.tab.toast.toast?.useFull == true)
    }

    @Test func aRemoteHostFetchesTheFullCapture() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        #expect(rig.device.fullCalls == 1)
        #expect(rig.reads.read.isEmpty)
        #expect(rig.board.copied.last == Self.png(100))
        #expect(rig.tab.toast.toast?.useFull == true)
    }

    @Test func offReturnsToInlineAndOnAgainDoesNotRefetch() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        await rig.tab.applyFullResolution(false)
        #expect(rig.board.copied.last == Self.inline)
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.tab.toast.toast?.fullState == .idle)
        #expect(rig.tab.toast.toast?.savePNG == Self.inline)
        await rig.tab.applyFullResolution(true)
        #expect(rig.device.fullCalls == 1)
        #expect(rig.board.copied.last == Self.png(100))
        #expect(rig.tab.toast.toast?.useFull == true)
    }

    @Test func aFailedFetchKeepsTheInlineImageAndShowsWhy() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        rig.device.fullFailure = ProtocolError(code: .simulatorUnavailable, message: "Gone")
        await rig.tab.applyFullResolution(true)
        #expect(rig.tab.toast.toast?.useFull == false)
        guard case .failed(let text)? = rig.tab.toast.toast?.fullState else {
            Issue.record("expected a failure, got \(String(describing: rig.tab.toast.toast?.fullState))")
            return
        }
        #expect(!text.isEmpty)
        #expect(rig.board.copied.last == Self.inline)
        #expect(rig.tab.toast.toast?.savePNG == Self.inline)
    }

    @Test func aFailedLocalReadFallsBackToOneFetch() async {
        let rig = await fullRig(isLocal: true)
        defer { rig.tab.hide() }
        rig.reads.result = .failure(CocoaError(.fileReadNoSuchFile))
        await rig.tab.applyFullResolution(true)
        #expect(rig.reads.read == [Self.fullPath])
        #expect(rig.device.fullCalls == 1)
        #expect(rig.tab.toast.toast?.useFull == true)
        #expect(rig.board.copied.last == Self.png(100))
    }

    @Test func aLocalReadAndAFetchThatBothFailEndFailed() async {
        let rig = await fullRig(isLocal: true)
        defer { rig.tab.hide() }
        rig.reads.result = .failure(CocoaError(.fileReadNoSuchFile))
        rig.device.fullFailure = ProtocolError(code: .simulatorUnavailable, message: "Gone")
        await rig.tab.applyFullResolution(true)
        #expect(rig.device.fullCalls == 1)
        guard case .failed? = rig.tab.toast.toast?.fullState else {
            Issue.record("expected a failure")
            return
        }
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.board.copied.last == Self.inline)
    }

    @Test func wrongSizeOrNonPNGBytesFail() async {
        let rig = await fullRig(isLocal: false, size: 100)
        defer { rig.tab.hide() }
        rig.device.fullBytes = Self.png(99)
        await rig.tab.applyFullResolution(true)
        guard case .failed(let text)? = rig.tab.toast.toast?.fullState else {
            Issue.record("expected a failure for the wrong size")
            return
        }
        #expect(text == "The full-resolution screenshot is no longer available")
        #expect(rig.board.copied.last == Self.inline)
        rig.device.fullBytes = Data(repeating: 0, count: 100)
        await rig.tab.applyFullResolution(true)
        guard case .failed? = rig.tab.toast.toast?.fullState else {
            Issue.record("expected a failure for non-PNG bytes")
            return
        }
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.board.copied.last == Self.inline)
    }

    @Test func aNewScreenshotDuringTheFetchIsNotTouchedByTheOldResult() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        let gate = Gate()
        rig.device.fullGate = gate
        let fetching = Task { await rig.tab.applyFullResolution(true) }
        #expect(await HostFixtures.eventually { rig.tab.toast.toast?.fullState == .loading })
        rig.device.shot = SimulatorScreenshot(png: Data([9]), attachmentID: nil)
        await rig.tab.takeScreenshot(rig.device, trigger: .copyAndToast)
        await gate.open()
        await fetching.value
        #expect(rig.tab.toast.toast?.png == Data([9]))
        #expect(rig.tab.toast.toast?.full == nil)
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.tab.toast.toast?.fullPNG == nil)
        #expect(rig.tab.toast.toast?.fullState == .idle)
        #expect(rig.board.copied.last == Data([9]))
    }

    @Test func dismissingTheToastDuringTheFetchWritesNothing() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        let gate = Gate()
        rig.device.fullGate = gate
        let fetching = Task { await rig.tab.applyFullResolution(true) }
        #expect(await HostFixtures.eventually { rig.tab.toast.toast?.fullState == .loading })
        rig.tab.toast.dismiss()
        await gate.open()
        await fetching.value
        #expect(rig.tab.toast.toast == nil)
        #expect(rig.board.copied.last == Self.inline)
    }

    @Test func attachResetsTheFullResolutionState() async {
        let box = Box()
        let rig = await fullRig(isLocal: false, box: box)
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        rig.device.attachedShot = SimulatorScreenshot(
            png: Data([5]), attachmentID: Self.info.id, attachment: Self.info,
            full: SimulatorFullCapture(id: "g", size: 50, path: "/tmp/x/g.png"))
        await rig.tab.attach()
        let toast = rig.tab.toast.toast
        #expect(toast?.attach == .attached)
        #expect(toast?.full == SimulatorFullCapture(id: "g", size: 50, path: "/tmp/x/g.png"))
        #expect(toast?.fullPNG == nil)
        #expect(toast?.useFull == false)
        #expect(toast?.fullState == .idle)
    }

    @Test func togglingWithoutAFullCaptureDoesNothing() async {
        let rig = await fullRig(hasFull: false)
        defer { rig.tab.hide() }
        await rig.tab.applyFullResolution(true)
        #expect(rig.reads.read.isEmpty)
        #expect(rig.device.fullCalls == 0)
        #expect(rig.tab.toast.toast?.useFull == false)
        #expect(rig.board.copied.last == Self.inline)
    }

    @Test func aToggleWhileLoadingIsIgnored() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        let gate = Gate()
        rig.device.fullGate = gate
        let fetching = Task { await rig.tab.applyFullResolution(true) }
        #expect(await HostFixtures.eventually { rig.tab.toast.toast?.fullState == .loading })
        await rig.tab.applyFullResolution(false)
        #expect(rig.tab.toast.toast?.fullState == .loading)
        await gate.open()
        await fetching.value
        #expect(rig.device.fullCalls == 1)
        #expect(rig.tab.toast.toast?.useFull == true)
    }

    @Test func theSavePanelWritesTheSelectedResolution() async {
        let rig = await fullRig(isLocal: false)
        defer { rig.tab.hide() }
        #expect(rig.tab.toast.toast?.savePNG == Self.inline)
        await rig.tab.applyFullResolution(true)
        #expect(rig.tab.toast.toast?.savePNG == Self.png(100))
    }
}
