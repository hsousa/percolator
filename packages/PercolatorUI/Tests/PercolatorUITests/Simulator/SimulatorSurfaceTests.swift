#if os(macOS)
import AppKit
import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A minimal scripted `SimulatorSource` (Client's test fake isn't visible here): one follow (a stream or a refusal), a
/// fixed `simulator.attach` answer, `.accepted` otherwise; lanes are inert.
private final class SurfaceSource: SimulatorSource, @unchecked Sendable {
    private let lock = NSLock()
    private var follows: [Result<AsyncStream<SimulatorState>, ProtocolError>]
    private let attach: Response
    private var sent: [Request] = []
    var requests: [Request] { lock.withLock { sent } }

    init(follow: Result<AsyncStream<SimulatorState>, ProtocolError>, attach: Response) {
        follows = [follow]
        self.attach = attach
    }

    func follow(simulators session: SessionID) async throws -> SimulatorStateFollow {
        let next = lock.withLock { follows.isEmpty ? nil : follows.removeFirst() }
        switch next {
        case .success(let states)?: return SimulatorStateFollow(id: UUID(), states: states)
        case .failure(let error)?: throw error
        case nil: throw ClientError.connectionClosed
        }
    }

    func unfollow(simulators session: SessionID, id: UUID) async {}

    func request(_ request: Request) async throws -> Response {
        lock.withLock { sent.append(request) }
        if case .simulatorAttach = request { return attach }
        return .accepted
    }

    func openSimulatorLane(
        streamID: UInt32, sink: any SimulatorFrameSink, maxLongSide: UInt16, codecPrefs: [SimulatorCodec],
        clock: @escaping @Sendable () -> UInt64, restartOnDecodeFailure: Bool
    ) async -> SimulatorLane {
        SimulatorLane(streamID: streamID, sink: sink, maxLongSide: maxLongSide, codecPrefs: codecPrefs, clock: clock,
                      send: { _ in }, restartOnDecodeFailure: restartOnDecodeFailure)
    }

    func closeSimulatorLane(_ lane: SimulatorLane) async {}
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SimulatorSurfaceTests {
    nonisolated static let host = HostID(rawValue: "h")
    static let session = SessionID(host: host, local: "s")
    static let udid = "6F1D2B3A-0000-4000-8000-000000000001"

    static func device(_ state: SimulatorBootState, udid: String = udid, name: String = "iPhone 17 Pro") -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: name, runtime: "iOS 27.0", state: state, isAvailable: true)
    }

    static func state(_ boot: SimulatorBootState, status: SimulatorWorkerStatus = .running,
                      capabilities: [String] = ["axSettings", "hid", "rotation"]) -> SimulatorState {
        SimulatorState(sessionID: session, devices: [device(boot)],
                       attached: [SimulatorDeviceState(udid: udid, status: status, capabilities: capabilities)])
    }

    static func attached(ring: String?) -> Response {
        .simulatorAttached(SimulatorAttached(udid: udid, streamID: SimulatorWire.streamFlag | 1, width: 4, height: 2,
                                             orientationDegrees: 0, ringName: ring))
    }

    static let inert = SimulatorSurfaceActions(
        pick: { _ in }, shutDown: {}, erase: {}, press: { _ in }, rotate: {}, screenshot: { _ in }, control: { _, _ in },
        recover: {}, retryAccessibility: {}, retryDecode: {}, toastAttach: {}, toastSave: {}, toastReveal: {}, fold: { _ in })

    // MARK: Pure: overlay content

    private func content(_ overlay: SimulatorOverlay, device: SimulatorDevice? = device(.booted), hasUDID: Bool = true,
                         retry: Bool = false) -> SimulatorOverlayContent? {
        SimulatorOverlayContent.make(overlay, label: .make(device, hasUDID: hasUDID), device: device, hasUDID: hasUDID,
                                     offersStreamRetry: retry)
    }

    @Test func eachOverlayHasItsIdAndButton() {
        #expect(content(.none) == nil)
        #expect(content(.connecting)?.id == "simulator-connecting")
        #expect(content(.connecting)?.action == nil)
        #expect(content(.connecting, retry: true)?.action == .retryStream)
        #expect(content(.noPicture)?.id == "simulator-no-picture")
        #expect(content(.fused)?.id == "simulator-fused")
        #expect(content(.fused)?.action == .recover)
        let failed = content(.attachFailed("Worker fused"))
        #expect(failed?.id == "simulator-attach-failed")
        #expect(failed?.action == .recover, "a refused attach offers Recover like a fused worker")
        #expect(failed?.message == "Worker fused")
        #expect(content(.decodeFailed)?.id == "simulator-decode-failed")
        #expect(content(.decodeFailed)?.action == .retryDecode)
        #expect(content(.elsewhere)?.id == "simulator-elsewhere")
        #expect(content(.elsewhere)?.action == .showHere)
        let unavailable = content(.unavailable("No Xcode"))
        #expect(unavailable?.id == "simulator-unavailable")
        #expect(unavailable?.message == "No Xcode")
        #expect(unavailable?.action == nil)
    }

    @Test func actionIdsMatchTheAccessibilityContract() {
        #expect(SimulatorOverlayContent.Action.recover.id == "simulator-recover")
        #expect(SimulatorOverlayContent.Action.retryDecode.id == "simulator-decode-retry")
        #expect(SimulatorOverlayContent.Action.showHere.id == "simulator-show-here")
        #expect(SimulatorOverlayContent.Action.retryStream.id == "simulator-stream-retry")
    }

    @Test func notBootedIsWordedFromTheBootState() throws {
        let booting = try #require(content(.notBooted, device: Self.device(.booting)))
        #expect(booting.id == "simulator-not-booted")
        #expect(booting.showsProgress)
        #expect(booting.title?.contains("starting up") == true)
        #expect(booting.title?.contains("shut down") == false, "a booting device never reads as off")
        let stopping = try #require(content(.notBooted, device: Self.device(.shuttingDown)))
        #expect(stopping.showsProgress)
        #expect(stopping.title?.contains("shutting down") == true)
        let off = try #require(content(.notBooted, device: Self.device(.shutdown)))
        #expect(!off.showsProgress)
        #expect(off.title == "iPhone 17 Pro is shut down")
        #expect(off.systemImage == "power")
        #expect(content(.notBooted, device: Self.device(.unknown))?.title?.contains("isn't running") == true)
        #expect(content(.notBooted, device: nil, hasUDID: false)?.title == "No simulator chosen")
        #expect(content(.notBooted, device: nil, hasUDID: true)?.title == "This simulator is no longer available")
    }

    // MARK: Pure: surface model

    private func model(
        phase: SimulatorSession.Phase = .live, udid: String? = udid, device: SimulatorDevice? = device(.booted),
        deviceState: SimulatorDeviceState? = SimulatorDeviceState(udid: udid, status: .running, capabilities: ["hid", "rotation"]),
        attachment: SimulatorAttached? = SimulatorAttached(udid: udid, streamID: 1, width: 4, height: 2, orientationDegrees: 0,
                                                           ringName: "/r"),
        attachError: String? = nil, mode: SimulatorStream.Mode = .ring(name: "/r", generation: 1),
        decode: SimulatorStream.Decode = .ok
    ) -> SimulatorSurfaceModel {
        SimulatorSurfaceModel.make(phase: phase, udid: udid, devices: device.map { [$0] } ?? [],
                                   deviceState: deviceState, attachment: attachment, attachError: attachError, mode: mode,
                                   decode: decode)
    }

    @Test func theSurfaceModelPassesTheAttachErrorIntoTheOverlay() {
        let refused = model(attachment: nil, attachError: "Worker fused", mode: .waiting)
        #expect(refused.overlay == .attachFailed("Worker fused"))
        #expect(refused.content?.action == .recover)
    }

    @Test func aFailedDecodeOffersRetryEvenWhileWaiting() {
        #expect(model(mode: .waiting, decode: .failed).content?.action == .retryDecode)
        #expect(model(mode: .lane(streamID: 1), decode: .failed).content?.action == .retryDecode)
    }

    @Test func aStoppedLaneWithTheAttachmentStillHeldOffersRetry() {
        let stalled = model(mode: .waiting)
        #expect(stalled.overlay == .connecting)
        #expect(stalled.content?.action == .retryStream)
        #expect(model(attachment: nil, mode: .waiting).content?.action == nil, "no attachment yet: plain spinner")
        #expect(model(phase: .reconnecting, mode: .waiting).content?.action == nil, "reconnecting: the session re-attaches")
        #expect(!SimulatorSurfaceModel.offersStreamRetry(phase: .loading, mode: .waiting, hasAttachment: true))
        #expect(!SimulatorSurfaceModel.offersStreamRetry(phase: .live, mode: .noPicture, hasAttachment: true))
        #expect(SimulatorSurfaceModel.offersStreamRetry(phase: .live, mode: .waiting, hasAttachment: true))
    }

    @Test func theModelCarriesLabelSectionsToolbarAndReadBackValues() {
        var settings = SimulatorSettingValues()
        settings.appearance = "dark"
        let live = model(deviceState: SimulatorDeviceState(udid: Self.udid, status: .running, capabilities: ["hid"], settings: settings))
        #expect(live.label == SimulatorDeviceLabel(title: "iPhone 17 Pro", subtitle: "iOS 27.0"))
        #expect(live.sections.booted.map(\.udid) == [Self.udid])
        #expect(live.toolbar.home && !live.toolbar.rotate)
        #expect(live.values.appearance == "dark")
        #expect(live.controls.sections.contains(.accessibilityUnavailable(reason: SimulatorControlsModel.defaultAXReason)))
        #expect(model(deviceState: nil).values == SimulatorSettingValues())
    }

    @Test func theModelPassesTheFoldableHingeIntoTheToolbar() {
        let duo = model(deviceState: SimulatorDeviceState(udid: Self.udid, status: .running, capabilities: ["hid", "fold"],
                                                         foldable: true, hinge: 42))
        #expect(duo.toolbar.foldable && duo.toolbar.pose && duo.toolbar.hinge == 42)
        let unknown = model(deviceState: SimulatorDeviceState(udid: Self.udid, status: .running, capabilities: ["fold"], foldable: true))
        #expect(unknown.toolbar.foldable && unknown.toolbar.hinge == nil)
        let single = model()
        #expect(!single.toolbar.foldable && !single.toolbar.pose && single.toolbar.hinge == nil)
        // A hinge on a non-foldable state never reaches the toolbar.
        let stray = model(deviceState: SimulatorDeviceState(udid: Self.udid, status: .running, capabilities: ["fold"], hinge: 90))
        #expect(stray.toolbar.hinge == nil && !stray.toolbar.pose)
    }

    @Test func dimmingFollowsBlockingOverlaysAndTheSheet() {
        for overlay in [SimulatorOverlay.fused, .notBooted, .attachFailed("x"), .decodeFailed, .elsewhere] {
            #expect(SimulatorSurfaceModel.dimmed(overlay, sheetOpen: false), "\(overlay)")
        }
        for overlay in [SimulatorOverlay.none, .connecting, .noPicture, .unavailable("x")] {
            #expect(!SimulatorSurfaceModel.dimmed(overlay, sheetOpen: false), "\(overlay)")
            #expect(SimulatorSurfaceModel.dimmed(overlay, sheetOpen: true), "\(overlay)")
        }
    }

    @Test func narrowSurfacesGetASheetWideOnesADockedPanel() {
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: true, enabled: true, width: 400) == .sheet)
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: true, enabled: true, width: 639.9) == .sheet)
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: true, enabled: true, width: 640) == .docked)
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: true, enabled: true, width: 900) == .docked)
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: false, enabled: true, width: 900) == nil)
        #expect(SimulatorSurfaceModel.controlsPlacement(shown: true, enabled: false, width: 900) == nil,
                "a device that stops being booted hides the panel")
    }

    @Test func aDisabledControlsButtonResetsThePanel() {
        #expect(SimulatorSurfaceModel.closesControls(enabled: false))
        #expect(!SimulatorSurfaceModel.closesControls(enabled: true))
    }

    // MARK: Pure: erase hand-off

    @Test func eraseFromTheOpenPopoverConfirmsOnlyOnceItClosed() {
        var erase = SimulatorEraseRequest()
        let atClick = erase.request(popoverShown: true)
        #expect(!atClick, "no alert while the popover still shows")
        #expect(erase.pending)
        let stillShown = erase.popoverChanged(shown: true)
        #expect(!stillShown)
        let closed = erase.popoverChanged(shown: false)
        #expect(closed, "the popover closed: confirm")
        #expect(!erase.pending)
        let again = erase.popoverChanged(shown: false)
        #expect(!again, "confirmed once")
    }

    @Test func eraseWithNoPopoverConfirmsAtOnceAndClosingWithoutEraseNeverConfirms() {
        var erase = SimulatorEraseRequest()
        let closedIdle = erase.popoverChanged(shown: false)
        #expect(!closedIdle)
        let direct = erase.request(popoverShown: false)
        #expect(direct)
        #expect(!erase.pending)
        // A second round works the same (a request never sticks).
        let second = erase.request(popoverShown: true)
        let secondClosed = erase.popoverChanged(shown: false)
        #expect(!second && secondClosed)
    }

    // MARK: Pure: labels

    @Test func accessibilityLabelsNameTheDeviceAndTheBootAction() {
        #expect(SimulatorToolbar.deviceAccessibilityLabel(.init(title: "iPhone 17 Pro", subtitle: "iOS 27.0"))
                == "Device: iPhone 17 Pro, iOS 27.0")
        #expect(SimulatorToolbar.deviceAccessibilityLabel(.init(title: "Choose Simulator", subtitle: nil))
                == "Device: Choose Simulator")
        #expect(SimulatorToolbar.fullName(.init(title: "iPhone 17 Pro", subtitle: "iOS 27.0")) == "iPhone 17 Pro, iOS 27.0")
        #expect(SimulatorToolbar.fullName(.init(title: "Choose Simulator", subtitle: nil)) == "Choose Simulator")
        #expect(SimulatorDevicePicker.rowLabel(Self.device(.booted)) == "iPhone 17 Pro, iOS 27.0")
        #expect(SimulatorDevicePicker.rowLabel(Self.device(.booting)) == "iPhone 17 Pro, iOS 27.0")
        #expect(SimulatorDevicePicker.rowLabel(Self.device(.shutdown)) == "Boot iPhone 17 Pro, iOS 27.0")
    }

    @Test func everyControlValueHasADisplayName() {
        for size in SimulatorControlsModel.contentSizes { #expect(SimulatorControlsText.contentSize(size) != size) }
        for filter in SimulatorControlsModel.colorFilters { #expect(SimulatorControlsText.colorFilter(filter) != filter) }
        #expect(SimulatorControlsText.contentSize("future-size") == "future-size")
    }

    @Test func theToastAttachButtonFollowsTheAttachState() {
        let idle = SimulatorToastAttachPresentation.make(.idle)
        #expect(idle.enabled && !idle.showsProgress && idle.failure == nil && idle.title == "Attach to Message")
        let attaching = SimulatorToastAttachPresentation.make(.attaching)
        #expect(!attaching.enabled && attaching.showsProgress)
        let attached = SimulatorToastAttachPresentation.make(.attached)
        #expect(!attached.enabled && attached.title == "Attached")
        let failed = SimulatorToastAttachPresentation.make(.failed("No agent"))
        #expect(failed.enabled && failed.failure == "No agent" && failed.title == "Attach to Message")
    }

    // MARK: Hosting smoke

    fileprivate struct Scenario {
        let session: SimulatorSession
        let stream: SimulatorStream
        let feed: AsyncStream<SimulatorState>.Continuation?
        var source: SurfaceSource?

        func stop() async {
            feed?.finish()
            await stream.stop()
            await session.stop()
        }
    }

    private func scenario(_ initial: SimulatorState?, refusal: ProtocolError? = nil, attach: Response = attached(ring: nil),
                          until ready: @MainActor (SimulatorSession, SimulatorStream) -> Bool) async -> Scenario {
        let (states, feed) = AsyncStream.makeStream(of: SimulatorState.self)
        let source = SurfaceSource(follow: refusal.map { .failure($0) } ?? .success(states), attach: attach)
        let session = SimulatorSession(key: SimulatorKey(session: Self.session, udid: Self.udid), source: { source })
        let stream = SimulatorStream(session: session, isLocal: true, sink: nil, source: { source })
        session.start()
        stream.start()
        if let initial { feed.yield(initial) }
        #expect(await waitUntil { ready(session, stream) })
        return Scenario(session: session, stream: stream, feed: feed, source: source)
    }

    private func host(_ scenario: Scenario, width: CGFloat, controlsShown: Bool, toast: SimulatorScreenshotToastModel? = nil) {
        let view = SimulatorSurface(session: scenario.session, stream: scenario.stream, decoder: nil,
                                    toast: toast ?? SimulatorScreenshotToastModel(), isLocalHost: true, actions: Self.inert,
                                    controlsShown: controlsShown)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width >= 0)
    }

    private func hostBothWidths(_ scenario: Scenario) {
        for width in [CGFloat(400), 900] {
            host(scenario, width: width, controlsShown: false)
            host(scenario, width: width, controlsShown: true)
        }
    }

    private func overlay(of scenario: Scenario) -> SimulatorOverlay {
        SimulatorOverlay.make(phase: scenario.session.phase, device: scenario.session.device,
                              deviceState: scenario.session.deviceState, mode: scenario.stream.mode,
                              decode: scenario.stream.decode, attachError: scenario.session.attachError)
    }

    @Test func connectingRendersAtBothWidths() async {
        let running = await scenario(nil) { session, _ in session.phase == .loading }
        #expect(overlay(of: running) == .connecting)
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aBootedDeviceWithoutARingRendersNoPicture() async {
        let running = await scenario(Self.state(.booted)) { _, stream in stream.mode == .noPicture }
        #expect(overlay(of: running) == .noPicture)
        let toast = SimulatorScreenshotToastModel()
        toast.show(png: Data())
        for width in [CGFloat(400), 900] { host(running, width: width, controlsShown: true, toast: toast) }
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aRingPictureRendersWithoutAnOverlay() async throws {
        let ring = try TestRing()
        defer { ring.close() }
        let running = await scenario(Self.state(.booted), attach: Self.attached(ring: ring.name)) { _, stream in
            if case .ring = stream.mode { return true }
            return false
        }
        #expect(overlay(of: running) == SimulatorOverlay.none)
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aShutDownDeviceRendersNotBooted() async {
        let running = await scenario(Self.state(.shutdown)) { session, _ in session.phase == .live }
        #expect(overlay(of: running) == .notBooted)
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aBootingDeviceRendersNotBooted() async {
        let running = await scenario(Self.state(.booting)) { session, _ in session.phase == .live }
        #expect(overlay(of: running) == .notBooted)
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aFusedWorkerRenders() async {
        let running = await scenario(Self.state(.booted, status: .fused)) { session, _ in session.phase == .live }
        #expect(overlay(of: running) == .fused)
        hostBothWidths(running)
        await running.stop()
    }

    @Test func aRefusedAttachRendersAttachFailed() async {
        let refused = Response.failure(ProtocolError(code: .simulatorUnavailable, message: "Worker failed"))
        let running = await scenario(Self.state(.booted), attach: refused) { session, _ in
            session.phase == .live && session.attachError != nil
        }
        #expect(overlay(of: running) == .attachFailed("Worker failed"))
        hostBothWidths(running)
        await running.stop()
    }

    @Test func unavailableSimulatorsRender() async {
        let refusal = ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")
        let running = await scenario(nil, refusal: refusal) { session, _ in
            if case .unavailable = session.phase { return true }
            return false
        }
        #expect(overlay(of: running) == .unavailable("Simulators aren't available"))
        hostBothWidths(running)
        await running.stop()
    }

    /// The stream-only overlays (a failed decode, another window's lane) need a remote lane to reach; their view renders
    /// from the same content the surface builds.
    @Test(arguments: [SimulatorOverlay.decodeFailed, .elsewhere, .fused, .attachFailed("x"), .notBooted, .noPicture,
                      .connecting, .unavailable("x")])
    func everyOverlayViewRenders(_ overlay: SimulatorOverlay) throws {
        let content = try #require(SimulatorOverlayContent.make(
            overlay, label: .make(Self.device(.booted), hasUDID: true), device: Self.device(.shutdown), hasUDID: true,
            offersStreamRetry: true))
        for width in [CGFloat(400), 900] {
            let hosting = NSHostingView(rootView: SimulatorOverlayView(content: content, actions: Self.inert))
            hosting.frame = CGRect(x: 0, y: 0, width: width, height: 800)
            hosting.layoutSubtreeIfNeeded()
        }
    }

    /// The width a view settles on when offered `width` (its minimum when that is less than it needs).
    private func settledWidth(_ view: some View, offered width: CGFloat) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 2000)).width
    }

    private func toolbar(_ layout: SimulatorToolbarLayout, title: String, foldable: Bool = false) -> some View {
        let devices = [Self.device(.booted)]
        return SimulatorToolbar(
            label: .init(title: title, subtitle: "iOS 27.0"),
            state: .init(home: true, lock: true, rotate: true, screenshot: true, controls: true,
                         foldable: foldable, pose: foldable, hinge: foldable ? 90 : nil), layout: layout,
            sections: .make(devices: devices, current: Self.udid), current: Self.udid, controlsShown: .constant(false),
            actions: Self.inert, onConfirmErase: {})
    }

    /// Down to a 200 pt pane (toolbar padding 8 each side) the compact toolbar fits, even with a long device name; the wide
    /// one fits from its threshold. The ~229 pt side region on a 1024 pt window is the case that overflowed.
    @Test(arguments: [CGFloat(184), 213, 252])
    func theCompactToolbarFitsNarrowPanes(_ width: CGFloat) {
        for title in ["iPhone 17 Pro", "iPad Pro 13-inch (M5) with a very long name"] {
            for foldable in [false, true] {
                #expect(settledWidth(toolbar(.compact, title: title, foldable: foldable), offered: width) <= width)
            }
        }
    }

    /// Compact folds Pose into the overflow menu: a foldable compact toolbar is no wider than a single-screen one.
    @Test func theCompactToolbarHasNoStandalonePoseButton() {
        let plain = settledWidth(toolbar(.compact, title: "iPhone Duo"), offered: 184)
        #expect(settledWidth(toolbar(.compact, title: "iPhone Duo", foldable: true), offered: 184) == plain)
        // Wide: Pose adds a button (offered too little, each settles on its minimum).
        let wide = settledWidth(toolbar(.wide, title: "iPhone Duo"), offered: 100)
        #expect(settledWidth(toolbar(.wide, title: "iPhone Duo", foldable: true), offered: 100) > wide)
    }

    @Test func theWideToolbarFitsFromItsThreshold() {
        let width = CGFloat(SimulatorToolbarLayout.wideMinWidth) - 16
        #expect(settledWidth(toolbar(.wide, title: "iPhone 17 Pro"), offered: width) <= width)
        let foldableWidth = CGFloat(SimulatorToolbarLayout.foldableWideMinWidth) - 16
        #expect(settledWidth(toolbar(.wide, title: "iPhone Duo", foldable: true), offered: foldableWidth) <= foldableWidth,
                "Pose fits from the foldable threshold")
        // The old failure: wide in the side region needs more than it gets.
        #expect(settledWidth(toolbar(.wide, title: "iPhone 17 Pro"), offered: 213) > 213)
    }

    /// The controls sheet in a ~229 pt side region: the panel gets the pane less the sheet's padding (8 each side).
    @Test func theControlsPanelFitsANarrowSheet() {
        let model = SimulatorControlsModel.make(state: nil)
        let panel = SimulatorControlsPanel(model: model, values: SimulatorSettingValues(), actions: Self.inert, onClose: {})
        for width in [CGFloat(184), 213] {
            #expect(settledWidth(panel, offered: width) <= width)
        }
    }

    @Test func thePickerRendersEmptyAndListed() {
        for devices in [[], [Self.device(.booted), Self.device(.shutdown, udid: "OTHER", name: "iPad")]] {
            let picker = SimulatorDevicePicker(sections: .make(devices: devices, current: Self.udid), current: Self.udid,
                                               actions: Self.inert, onErase: {})
            let hosting = NSHostingView(rootView: picker)
            hosting.frame = CGRect(x: 0, y: 0, width: 300, height: 400)
            hosting.layoutSubtreeIfNeeded()
        }
    }

    /// The Pose popover keeps its fixed 280 pt width for an unknown hinge, each pose and out-of-range/NaN ones (the three
    /// localized pose buttons, slider and readout fit it), lays out with a positive height, and rendering sends no fold.
    @Test(arguments: [nil as Double?, 0, 90, 180, 500, .nan])
    func thePosePopoverKeepsItsWidthAndSendsNothingOnRender(hinge: Double?) {
        var folds: [Double] = []
        let popover = SimulatorPosePopover(hinge: hinge, fold: { folds.append($0) })
        let size = NSHostingController(rootView: popover).sizeThatFits(in: CGSize(width: 2000, height: 2000))
        #expect(size.width == 280, "\(size)")
        #expect(size.height > 0)
        #expect(settledWidth(popover, offered: 100) == size.width, "the pose row fits inside the fixed width")
        #expect(folds.isEmpty)
    }

    @Test(arguments: [SimulatorScreenshotToastModel.Attach.idle, .attaching, .attached, .failed("No agent")])
    func theToastRendersEveryAttachState(_ attach: SimulatorScreenshotToastModel.Attach) {
        let toast = SimulatorScreenshotToastModel.Toast(png: Data(), savedURL: URL(filePath: "/tmp/s.png"), attach: attach)
        for canReveal in [false, true] {
            let view = SimulatorScreenshotToast(toast: toast, canReveal: canReveal, actions: Self.inert, onDismiss: {})
            let hosting = NSHostingView(rootView: view)
            hosting.frame = CGRect(x: 0, y: 0, width: 400, height: 120)
            hosting.layoutSubtreeIfNeeded()
        }
    }

    // MARK: Keyboard (#348)

    @Test func hostKeysReachTheDeviceAsOrderedTextRequests() async throws {
        let ready = await scenario(Self.state(.booted, capabilities: ["hid", "keyboard"])) { session, _ in
            session.attachment != nil && session.canType
        }
        let source = try #require(ready.source)
        SimulatorSurface.forward([.text("ab"), .key("return"), .text("c")], to: ready.session)
        #expect(await waitUntil { Self.texts(source).count == 2 })
        let calls = Self.texts(source)
        #expect(calls.map(\.text) == ["ab", "c"])
        #expect(calls.map(\.keys) == [["return"], nil])
        #expect(calls.allSatisfy { $0.udid == Self.udid })
        await ready.stop()
    }

    @Test func nothingIsTypedWithoutTheKeyboardCapability() async throws {
        let ready = await scenario(Self.state(.booted)) { session, _ in session.attachment != nil }
        let source = try #require(ready.source)
        SimulatorSurface.forward([.text("a")], to: ready.session)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(Self.texts(source).isEmpty)
        await ready.stop()
    }

    private static func texts(_ source: SurfaceSource) -> [SimulatorTextParams] {
        source.requests.compactMap { if case .simulatorText(let params) = $0 { params } else { nil } }
    }

    /// In-process hosting builds no accessibility tree (the Mac UI test reads the id); this pins the contract and that the
    /// border lays out with the content-less shape sized by its frame.
    @Test func theFocusBorderKeepsItsIdentifierAndFillsItsFrame() {
        #expect(SimulatorKeyboardFocusBorder.identifier == "simulator-keyboard-focus")
        let hosting = NSHostingView(rootView: SimulatorKeyboardFocusBorder().frame(width: 100, height: 80))
        hosting.frame = CGRect(x: 0, y: 0, width: 100, height: 80)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width == 100 && hosting.fittingSize.height == 80)
    }
}
#endif
