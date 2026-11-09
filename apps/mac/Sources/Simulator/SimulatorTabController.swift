import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// What a simulator tab asks of its device (the shared `SimulatorSession`; a fake in tests).
@MainActor
protocol SimulatorDeviceControl: AnyObject {
    func boot(udid: String) async throws
    func shutdown() async throws
    func erase() async throws
    func rotate() async throws
    func fold(angle: Double) async throws
    func press(_ button: SimulatorButton) async throws
    func set(_ setting: SimulatorSetting, value: String) async throws
    func screenshot(attachTo agent: AgentID?) async throws -> SimulatorScreenshot
    func recover() async throws
}

extension SimulatorSession: SimulatorDeviceControl {}

/// One simulator tab view's state (#290): the lease on the shared `SimulatorSession` for the shown device, this view's
/// stream (and remote lane decoder), the screenshot toast and its auto-dismiss, and the surface's actions. The view
/// calls `show(udid:)` on appear and when the tab's device changes, `hide()` on disappear: no hold outlives the view.
@MainActor @Observable
final class SimulatorTabController {
    /// What the tab needs from the window and the host, read when an action runs.
    struct Hooks {
        /// `simulator.setTabDevice` for this tab (its refusal is the hook's to show).
        var setDevice: @MainActor (String) async -> Void
        /// The session's core agent now (Attach to Message's target); nil without one.
        var coreAgent: @MainActor () -> AgentID?
        /// Adds the committed screenshot to the agent's draft in this window; the draft's refusal comes back.
        var attach: @MainActor (AttachmentInfo, AgentID) -> String?
        /// The window's alert.
        var report: @MainActor (String) -> Void
        /// The window's "Show device frame" toggle (#351, `SceneModel.setSimulatorShowsFrame`: kept in its scene state).
        var setShowsFrame: @MainActor (Bool) -> Void = { _ in }
    }

    /// Before the toast closes on its own, restarted when an action on it ends.
    static let toastLifetime: Duration = .seconds(8)

    let sessionID: SessionID
    let isLocal: Bool
    let toast = SimulatorScreenshotToastModel()
    private(set) var lease: SessionLease<SimulatorSession>?
    private(set) var stream: SimulatorStream?
    /// The remote lane's decoder, one per stream; nil on This Mac (the picture is the ring).
    private(set) var decoder: LaneDecoder?
    /// Bumps per screenshot: the view flashes the picture.
    private(set) var flashes = 0

    @ObservationIgnored private let registry: SimulatorSessionRegistry
    @ObservationIgnored private let source: @MainActor () -> (any SimulatorSource)?
    @ObservationIgnored private let hooks: Hooks
    @ObservationIgnored private let screenshots: SimulatorScreenshotActions
    @ObservationIgnored private let control: @MainActor (SimulatorSession) -> any SimulatorDeviceControl
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var shownKey: SimulatorKey?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    /// Toast actions running (attach, save panel): the toast stays while any is.
    @ObservationIgnored private var toastBusy = 0

    init(
        sessionID: SessionID, isLocal: Bool, registry: SimulatorSessionRegistry,
        source: @escaping @MainActor () -> (any SimulatorSource)?, hooks: Hooks,
        screenshots: SimulatorScreenshotActions = SimulatorScreenshotActions(),
        control: @escaping @MainActor (SimulatorSession) -> any SimulatorDeviceControl = { $0 },
        now: @escaping () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.sessionID = sessionID
        self.isLocal = isLocal
        self.registry = registry
        self.source = source
        self.hooks = hooks
        self.screenshots = screenshots
        self.control = control
        self.now = now
        self.sleep = sleep
    }

    /// The key this view holds (nil while hidden).
    var heldKey: SimulatorKey? { lease == nil ? nil : shownKey }

    // MARK: Lifecycle

    /// Holds `udid`'s session and runs a stream over it. Another device releases the old key first; the same one
    /// already held does nothing.
    func show(udid: String?) {
        let key = SimulatorKey(session: sessionID, udid: udid)
        if lease != nil, shownKey == key { return }
        hide()
        shownKey = key
        let held = SessionLease.acquire(key, from: registry)
        lease = held
        let sink = isLocal ? nil : LaneDecoder()
        decoder = sink
        let made = SimulatorStream(session: held.session, isLocal: isLocal, sink: sink, source: source)
        stream = made
        made.start()
    }

    /// Stops the stream and releases the hold (the last one detaches the device); the toast and its timer go.
    func hide() {
        dismissTask?.cancel()
        dismissTask = nil
        toast.dismiss()
        // Immediate: the stream is marked stopped before this returns, so a ring callback that lands later can't
        // re-attach the session being stopped.
        if let made = stream { Task.immediate { await made.stop() } }
        stream = nil
        decoder = nil
        let held = lease
        lease = nil
        held?.release()
    }

    // MARK: Actions

    var actions: SimulatorSurfaceActions {
        SimulatorSurfaceActions(
            pick: { [weak self] pick in self?.pick(pick) },
            shutDown: { [weak self] in self?.run { try await $0.shutdown() } },
            erase: { [weak self] in self?.run { try await $0.erase() } },
            press: { [weak self] button in self?.run { try await $0.press(button) } },
            rotate: { [weak self] in self?.run { try await $0.rotate() } },
            screenshot: { [weak self] optionDown in self?.screenshot(optionDown: optionDown) },
            control: { [weak self] setting, value in self?.run { try await $0.set(setting, value: value) } },
            recover: { [weak self] in self?.run { try await $0.recover() } },
            retryAccessibility: { [weak self] in self?.run { try await $0.recover() } },
            retryDecode: { [weak self] in self?.stream?.retry() },
            toastAttach: { [weak self] in self?.attachToMessage() },
            toastSave: { [weak self] in self?.saveWithPanel() },
            toastReveal: { [weak self] in self?.reveal() },
            fold: { [weak self] angle in self?.run { try await $0.fold(angle: angle) } },
            setShowsFrame: { [weak self] shows in self?.hooks.setShowsFrame(shows) }
        )
    }

    /// A device frame's PNG from the shown device's session (#351; cached there); nil without a lease.
    func frameImage(for frame: SimulatorFrame) async -> Data? {
        guard let session = lease?.session else { return nil }
        return await session.frameImage(for: frame)
    }

    private var device: (any SimulatorDeviceControl)? { lease.map { control($0.session) } }

    /// Runs `work` on the device; a refusal shows in the window's alert.
    private func run(_ work: @escaping @MainActor (any SimulatorDeviceControl) async throws -> Void) {
        guard let device else { return }
        let report = hooks.report
        Task {
            do { try await work(device) } catch { report(UserMessage.text(for: error)) }
        }
    }

    func pick(_ pick: SimulatorPickerSections.Pick) {
        let setDevice = hooks.setDevice
        switch pick {
        case .select(let udid):
            Task { await setDevice(udid) }
        case .bootAndSelect(let udid):
            guard let device else { return }
            let report = hooks.report
            Task {
                do {
                    try await device.boot(udid: udid)
                } catch {
                    report(UserMessage.text(for: error))
                    return
                }
                await setDevice(udid)
            }
        }
    }

    /// Plain click: copy + toast. Option-click: straight to the Desktop (also copied, as the toast says), toast with
    /// the file. A failed capture or write shows in the window's alert.
    func screenshot(optionDown: Bool) {
        guard let device else { return }
        Task { await takeScreenshot(device, trigger: SimulatorScreenshotFlow.trigger(optionDown: optionDown)) }
    }

    /// `screenshot(optionDown:)`'s work, awaitable (tests).
    func takeScreenshot(_ device: any SimulatorDeviceControl, trigger: SimulatorScreenshotFlow.Trigger) async {
        let shot: SimulatorScreenshot
        do {
            shot = try await device.screenshot(attachTo: nil)
        } catch {
            hooks.report(UserMessage.text(for: error))
            return
        }
        var saved: URL?
        if trigger == .saveToFile {
            do {
                saved = try screenshots.saveDirectly(shot.png, now: now())
            } catch {
                hooks.report(UserMessage.text(for: error))
                return
            }
        }
        screenshots.copy(shot.png)
        flashes += 1
        toast.show(png: shot.png)
        if let saved { toast.update { $0.savedURL = saved } }
        scheduleDismiss()
    }

    /// Attach to Message: a fresh capture committed to the session's core agent (the daemon keeps a copy only when
    /// attaching), added to this window's draft; the toast shows the attached picture.
    func attachToMessage() {
        Task { await attach() }
    }

    /// `attachToMessage()`'s work, awaitable (tests).
    func attach() async {
        guard let id = toast.toast?.id else { return }
        guard let agent = hooks.coreAgent() else {
            update(id) { $0.attach = .failed(String(localized: "This session has no agent")) }
            return
        }
        guard let device else { return }
        update(id) { $0.attach = .attaching }
        toastBusy += 1
        defer { endToastAction() }
        do {
            let shot = try await device.screenshot(attachTo: agent)
            guard let info = shot.attachment else {
                update(id) { $0.attach = .failed(String(localized: "The screenshot couldn't be attached")) }
                return
            }
            if let notice = hooks.attach(info, agent) {
                update(id) { $0.attach = .failed(notice) }
                return
            }
            update(id) {
                $0.png = shot.png
                $0.attach = .attached
            }
        } catch {
            update(id) { $0.attach = .failed(UserMessage.text(for: error)) }
        }
    }

    func saveWithPanel() {
        guard let shown = toast.toast else { return }
        toastBusy += 1
        Task {
            defer { endToastAction() }
            do {
                guard let url = try await screenshots.saveWithPanel(shown.png, now: now()) else { return }
                update(shown.id) { $0.savedURL = url }
            } catch {
                hooks.report(UserMessage.text(for: error))
            }
        }
    }

    /// Reveal in Finder: This Mac's files only.
    func reveal() {
        guard let url = toast.toast?.savedURL, SimulatorScreenshotFlow.canReveal(isLocalHost: isLocal, saved: url) else { return }
        screenshots.reveal(url)
    }

    // MARK: Toast

    /// Changes the toast only while it is still the one the action started on.
    private func update(_ id: UUID, _ change: (inout SimulatorScreenshotToastModel.Toast) -> Void) {
        guard toast.toast?.id == id else { return }
        toast.update(change)
    }

    private func endToastAction() {
        toastBusy -= 1
        if toastBusy == 0, toast.toast != nil { scheduleDismiss() }
    }

    /// Closes the shown toast after `toastLifetime`, unless an action on it is running then (its end restarts this).
    private func scheduleDismiss() {
        dismissTask?.cancel()
        guard let id = toast.toast?.id else { return }
        let sleep = sleep
        dismissTask = Task { [weak self] in
            do { try await sleep(Self.toastLifetime) } catch { return }
            guard let self, self.toastBusy == 0, self.toast.toast?.id == id else { return }
            self.toast.dismiss()
        }
    }
}
