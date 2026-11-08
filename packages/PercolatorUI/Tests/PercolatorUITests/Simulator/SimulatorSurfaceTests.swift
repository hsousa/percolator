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

    @Test func narrowSurfacesGetASheetWideOnesADockedPanelWhenPinned() {
        func place(_ state: SimulatorControlsState, _ enabled: Bool, _ width: Double) -> SimulatorControlsModel.Presentation? {
            SimulatorSurfaceModel.controlsPlacement(state: state, enabled: enabled, width: width)
        }
        #expect(place(.pinned, true, 400) == .sheet)
        #expect(place(.pinned, true, 639.9) == .sheet)
        #expect(place(.pinned, true, 640) == .docked)
        #expect(place(.pinned, true, 900) == .docked)
        #expect(place(.hidden, true, 900) == nil)
        #expect(place(.hidden, true, 400) == nil)
        #expect(place(.popover, true, 900) == nil, "a popover is no placement")
        #expect(place(.popover, true, 400) == nil, "a popover is no placement")
        #expect(place(.pinned, false, 900) == nil, "a device that stops being booted hides the panel")
    }

    @Test func aDisabledControlsButtonResetsThePanel() {
        #expect(SimulatorSurfaceModel.closesControls(enabled: false))
        #expect(!SimulatorSurfaceModel.closesControls(enabled: true))
    }

    // MARK: Pure: controls state machine (#354)

    @Test func theControlsButtonTogglesPopoverAndClosesAPinnedPanel() {
        #expect(SimulatorControlsState.hidden.toggledByButton == .popover)
        #expect(SimulatorControlsState.popover.toggledByButton == .hidden)
        #expect(SimulatorControlsState.pinned.toggledByButton == .hidden)
    }

    @Test func pinningSwitchesBetweenPopoverAndPinned() {
        #expect(SimulatorControlsState.popover.pinToggled == .pinned)
        #expect(SimulatorControlsState.pinned.pinToggled == .popover, "unpin reopens the popover")
        #expect(SimulatorControlsState.hidden.pinToggled == .hidden)
    }

    @Test func onlyAPopoverClosesWhenSwiftUIDismissesIt() {
        #expect(SimulatorControlsState.popover.dismissedByPopover == .hidden)
        #expect(SimulatorControlsState.pinned.dismissedByPopover == .pinned)
        #expect(SimulatorControlsState.hidden.dismissedByPopover == .hidden)
    }

    @Test func theBindingSettingFalseAfterPinningLeavesItPinned() {
        var state = SimulatorControlsState.popover
        state = state.pinToggled
        state = state.dismissedByPopover
        #expect(state == .pinned, "SwiftUI sets the popover binding false when popover -> pinned")
        state = state.pinToggled.dismissedByPopover
        #expect(state == .hidden, "unpin then an outside click")
    }

    /// VM-traced: the popover's close can reach the binding's setter while the state still reads `.popover`.
    @Test func aPinRequestMakesTheLatePopoverCloseAPinWhateverTheStateReads() {
        #expect(SimulatorControlsState.popover.dismissedByPopover(pinRequested: true) == .pinned, "state not yet written")
        #expect(SimulatorControlsState.pinned.dismissedByPopover(pinRequested: true) == .pinned)
        #expect(SimulatorControlsState.popover.dismissedByPopover(pinRequested: false) == .hidden, "a plain dismissal")
        #expect(SimulatorControlsState.pinned.dismissedByPopover(pinRequested: false) == .pinned)
        #expect(SimulatorControlsState.hidden.dismissedByPopover(pinRequested: false) == .hidden)
    }

    @Test(arguments: [SimulatorControlsState.hidden, .popover, .pinned])
    func aDeviceThatIsNoLongerBootedClosesEveryState(_ state: SimulatorControlsState) {
        let closed = state.whenEnabled(false)
        #expect(closed == .hidden)
        #expect(closed.whenEnabled(true) == .hidden, "re-enabling never reopens")
        #expect(state.whenEnabled(true) == state, "enabled leaves the state alone")
    }

    @Test func theControlsButtonReportsItsState() {
        #expect(SimulatorControlsState.hidden.accessibilityValue == "hidden")
        #expect(SimulatorControlsState.popover.accessibilityValue == "shown")
        #expect(SimulatorControlsState.pinned.accessibilityValue == "pinned")
    }

    @Test func thePanelHeaderShowsCloseOnlyWhenPinned() {
        let popover = SimulatorControlsHeader(pinned: false)
        #expect(!popover.showsClose)
        #expect(popover.pinSymbol == "pin")
        #expect(popover.pinLabel == "Pin Controls")
        #expect(popover.pinValue == "unpinned")
        let pinned = SimulatorControlsHeader(pinned: true)
        #expect(pinned.showsClose)
        #expect(pinned.pinSymbol == "pin.fill")
        #expect(pinned.pinLabel == "Unpin Controls")
        #expect(pinned.pinValue == "pinned")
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

    private func host(_ scenario: Scenario, width: CGFloat, controls: SimulatorControlsState, toast: SimulatorScreenshotToastModel? = nil) {
        let view = SimulatorSurface(session: scenario.session, stream: scenario.stream, decoder: nil,
                                    toast: toast ?? SimulatorScreenshotToastModel(), isLocalHost: true, actions: Self.inert,
                                    controls: controls)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width >= 0)
    }

    private func hostBothWidths(_ scenario: Scenario) {
        for width in [CGFloat(400), 900] {
            host(scenario, width: width, controls: .hidden)
            host(scenario, width: width, controls: .popover)
            host(scenario, width: width, controls: .pinned)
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
        for width in [CGFloat(400), 900] { host(running, width: width, controls: .pinned, toast: toast) }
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
            sections: .make(devices: devices, current: Self.udid), current: Self.udid, controls: .constant(.hidden),
            controlsModel: .make(state: nil), values: SimulatorSettingValues(), actions: Self.inert, onConfirmErase: {})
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

    /// The top bar holds only the device button, Screenshot and Controls: a foldable adds nothing to it at either layout.
    @Test func theTopBarHasNoDeviceStateButtons() {
        for layout in [SimulatorToolbarLayout.compact, .wide] {
            let plain = settledWidth(toolbar(layout, title: "iPhone Duo"), offered: 100)
            #expect(settledWidth(toolbar(layout, title: "iPhone Duo", foldable: true), offered: 100) == plain)
        }
    }

    // MARK: Bottom bar (#353)

    private static let allOn = SimulatorToolbarState(home: true, lock: true, rotate: true, screenshot: true, controls: true)
    private static let duoOn = SimulatorToolbarState(home: true, lock: true, rotate: true, screenshot: true, controls: true,
                                                     foldable: true, pose: true, hinge: 90)

    private func bottomBar(_ state: SimulatorToolbarState, _ layout: SimulatorBottomBarLayout) -> some View {
        SimulatorBottomBar(state: state, layout: layout, actions: Self.inert)
    }

    /// Down to a 200 pt pane (bar padding 8 each side) the compact bottom bar fits, the foldable's seven icons included.
    @Test(arguments: [CGFloat(184), 213, 252])
    func theCompactBottomBarFitsNarrowPanes(_ width: CGFloat) {
        for state in [Self.allOn, Self.duoOn] {
            #expect(settledWidth(bottomBar(state, .compact), offered: width) <= width, "foldable \(state.foldable)")
        }
    }

    /// The wide foldable bar (labels + inline slider) fits from its threshold less the bar's padding.
    @Test func theWideFoldableBottomBarFitsFromItsThreshold() {
        let width = CGFloat(SimulatorBottomBarLayout.foldableWideMinWidth) - 16
        let settled = settledWidth(bottomBar(Self.duoOn, .wide), offered: width)
        #expect(settled <= width && settled > 0)
        // Wide carries more than compact (labels, the slider and readout).
        #expect(settled > settledWidth(bottomBar(Self.duoOn, .compact), offered: width))
    }

    @Test func theBottomBarLaysOutEveryHingeWithoutFolding() {
        var folds: [Double] = []
        var actions = Self.inert
        actions.fold = { folds.append($0) }
        for hinge in [nil as Double?, 0, 90, 180, 500, .nan] {
            var state = Self.duoOn
            state.hinge = hinge
            for layout in [SimulatorBottomBarLayout.compact, .wide] {
                let hosting = NSHostingView(rootView: SimulatorBottomBar(state: state, layout: layout, actions: actions))
                hosting.frame = CGRect(x: 0, y: 0, width: 700, height: 80)
                hosting.layoutSubtreeIfNeeded()
                #expect(hosting.fittingSize.height > 0)
            }
        }
        #expect(folds.isEmpty)
    }

    @Test func theBottomBarModelFollowsTheToolbarState() {
        let off = SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: true, controls: true,
                                        foldable: true, pose: false, hinge: 0)
        let model = SimulatorBottomBarModel.make(state: off, layout: .compact)
        #expect(model.controls.map(\.control) == [.home, .lock, .rotate])
        #expect(model.controls.allSatisfy { !$0.enabled })
        #expect(model.poses.map(\.pose) == SimulatorPose.allCases)
        #expect(model.poses.allSatisfy { !$0.enabled })
        #expect(model.poses.map(\.active) == [true, false, false], "the hinge's pose stays highlighted while disabled")
        #expect(model.hinge == .popover(enabled: false))
        #expect(!model.labeled)

        var mixed = Self.duoOn
        mixed.lock = false
        mixed.hinge = 180
        let on = SimulatorBottomBarModel.make(state: mixed, layout: .wide)
        #expect(on.controls.map(\.enabled) == [true, false, true])
        #expect(on.poses.allSatisfy { $0.enabled })
        #expect(on.poses.map(\.active) == [false, false, true])
        #expect(on.hinge == .inline(enabled: true))
        #expect(on.labeled)

        // A hinge between poses highlights none; a single-screen device has no poses and no hinge.
        mixed.hinge = 45
        #expect(SimulatorBottomBarModel.make(state: mixed, layout: .wide).poses.allSatisfy { !$0.active })
        let single = SimulatorBottomBarModel.make(state: Self.allOn, layout: .wide)
        #expect(single.poses.isEmpty && single.hinge == nil && !single.labeled)
        #expect(single.controls.allSatisfy { $0.enabled })
    }

    @Test func bottomBarButtonsKeepTheirIdsAndSymbols() {
        #expect(SimulatorBottomBarModel.Control.allCases.map(\.identifier) == ["simulator-home", "simulator-lock", "simulator-rotate"])
        for control in SimulatorBottomBarModel.Control.allCases {
            #expect(NSImage(systemSymbolName: control.systemImage, accessibilityDescription: nil) != nil)
        }
        #expect(SimulatorBottomBarModel.hingeIdentifier == "simulator-pose-hinge")
        #expect(NSImage(systemSymbolName: SimulatorBottomBarModel.hingeSystemImage, accessibilityDescription: nil) != nil)
    }

    /// The compact hinge popover stays open only while poses are enabled and the bar is compact.
    @Test func theHingePopoverClosesWhenPoseTurnsOff() {
        #expect(SimulatorBottomBarModel.keepsHingePopover(pose: true, layout: .compact))
        #expect(!SimulatorBottomBarModel.keepsHingePopover(pose: false, layout: .compact))
        #expect(!SimulatorBottomBarModel.keepsHingePopover(pose: true, layout: .wide))
        #expect(!SimulatorBottomBarModel.keepsHingePopover(pose: false, layout: .wide))
    }

    // MARK: Hinge model

    @Test func aPoseButtonSendsItsFoldOnceAndDropsThePendingSliderValue() {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: ManualClock())
        hinge.beginDrag()
        hinge.change(42) { folds.append($0) }
        #expect(hinge.displayed(hinge: 180) == 42, "a drag shows its value")
        hinge.pick(.half) { folds.append($0) }
        #expect(folds == [90])
        #expect(hinge.displayed(hinge: 180) == 180, "back to the reported hinge")
        // The drag's release after the pick sends nothing more.
        hinge.endDrag { folds.append($0) }
        hinge.flush { folds.append($0) }
        #expect(folds == [90])
    }

    @Test func aDragSendsOnceOnRelease() {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: ManualClock())
        hinge.beginDrag()
        hinge.change(30) { folds.append($0) }
        hinge.change(60) { folds.append($0) }
        #expect(folds.isEmpty)
        hinge.endDrag { folds.append($0) }
        #expect(folds == [60])
        hinge.flush { folds.append($0) }
        #expect(folds == [60])
        #expect(hinge.displayed(hinge: 10) == 10)
    }

    /// A keyboard step waits for its debounce; closing the popover (flush) sends it at once, exactly once.
    @Test func aPendingStepIsSentOnFlushOnce() {
        var folds: [Double] = []
        let hinge = SimulatorHingeModel(clock: ManualClock())
        hinge.change(100) { folds.append($0) }
        #expect(folds.isEmpty && hinge.hasPendingCommit)
        hinge.flush { folds.append($0) }
        #expect(folds == [100])
        #expect(!hinge.hasPendingCommit)
        hinge.flush { folds.append($0) }
        #expect(folds == [100])
    }

    // MARK: Picture insets / toast

    @Test func thePictureIsPaddedByBothBarsAndTheToastSitsAboveTheBottomBar() {
        let insets = SimulatorSurfaceModel.pictureInsets(toolbarHeight: 44, bottomBarHeight: 52)
        #expect(insets.top == 44 && insets.bottom == 52)
        let bad = SimulatorSurfaceModel.pictureInsets(toolbarHeight: .nan, bottomBarHeight: -3)
        #expect(bad.top == 0 && bad.bottom == 0)
        #expect(SimulatorSurfaceModel.pictureInsets(toolbarHeight: .infinity, bottomBarHeight: 10).top == 0)
        // The bar's measured height already holds its own top padding: the toast sits right on it, never below Spacing.m.
        #expect(SimulatorSurfaceModel.toastBottomInset(bottomBarHeight: 52) == 52)
        #expect(SimulatorSurfaceModel.toastBottomInset(bottomBarHeight: 0) == Spacing.m)
        #expect(SimulatorSurfaceModel.toastBottomInset(bottomBarHeight: .nan) == Spacing.m)
    }

    @Test func theWideToolbarFitsFromItsThreshold() {
        let width = CGFloat(SimulatorToolbarLayout.wideMinWidth) - 16
        #expect(settledWidth(toolbar(.wide, title: "iPhone 17 Pro"), offered: width) <= width)
        #expect(settledWidth(toolbar(.wide, title: "iPad Pro 13-inch (M5) with a very long name"), offered: width) <= width,
                "a long name truncates")
    }

    /// The controls sheet in a ~229 pt side region: the panel gets the pane less the sheet's padding (8 each side).
    @Test func theControlsPanelFitsANarrowSheet() {
        let model = SimulatorControlsModel.make(state: nil)
        let panel = SimulatorControlsPanel(model: model, values: SimulatorSettingValues(), actions: Self.inert,
                                           pinned: true, onPin: {}, onClose: {})
        for width in [CGFloat(184), 213] {
            #expect(settledWidth(panel, offered: width) <= width)
        }
    }

    /// The popover's panel (unpinned header) in the fixed popover size, and the unpinned panel in a narrow width.
    @Test func theUnpinnedControlsPanelRendersInThePopoverSize() {
        let model = SimulatorControlsModel.make(state: nil)
        let panel = SimulatorControlsPanel(model: model, values: SimulatorSettingValues(), actions: Self.inert,
                                           pinned: false, onPin: {}, onClose: {})
        let hosting = NSHostingView(rootView: panel.frame(width: SimulatorControlsState.popoverWidth,
                                                          height: SimulatorControlsState.popoverHeight))
        hosting.frame = CGRect(x: 0, y: 0, width: SimulatorControlsState.popoverWidth, height: SimulatorControlsState.popoverHeight)
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.width <= SimulatorControlsState.popoverWidth)
        for width in [CGFloat(184), 213] { #expect(settledWidth(panel, offered: width) <= width) }
    }

    /// A popover state lays out nothing beside or over the picture: the bars still fit narrow panes with it.
    @Test(arguments: [CGFloat(184), 213, 252])
    func theBarsFitNarrowPanesWhileThePopoverIsOpen(_ width: CGFloat) {
        let devices = [Self.device(.booted)]
        let bar = SimulatorToolbar(
            label: .init(title: "iPhone 17 Pro", subtitle: "iOS 27.0"),
            state: .init(home: true, lock: true, rotate: true, screenshot: true, controls: true, foldable: false, pose: false,
                         hinge: nil), layout: .compact, sections: .make(devices: devices, current: Self.udid),
            current: Self.udid, controls: .constant(.popover), controlsModel: .make(state: nil),
            values: SimulatorSettingValues(), actions: Self.inert, onConfirmErase: {})
        #expect(settledWidth(bar, offered: width) <= width)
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

    /// The hinge control keeps its fixed width for an unknown hinge, each pose and out-of-range/NaN ones (slider and readout
    /// fit it), lays out with a positive height, and rendering sends no fold.
    @Test(arguments: [nil as Double?, 0, 90, 180, 500, .nan])
    func theHingeControlKeepsItsWidthAndSendsNothingOnRender(hinge: Double?) {
        var folds: [Double] = []
        let control = SimulatorHingeControl(model: SimulatorHingeModel(clock: ManualClock()), hinge: hinge, enabled: true,
                                            fold: { folds.append($0) })
        let size = NSHostingController(rootView: control).sizeThatFits(in: CGSize(width: 2000, height: 2000))
        #expect(size.width == SimulatorHingeControl.width, "\(size)")
        #expect(size.height > 0)
        #expect(settledWidth(control, offered: 100) == size.width)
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
