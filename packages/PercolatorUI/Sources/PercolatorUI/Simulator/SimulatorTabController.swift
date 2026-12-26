import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// What a simulator tab asks of its device (the shared `SimulatorSession`; a fake in tests).
@MainActor
public protocol SimulatorDeviceControl: AnyObject {
    func boot(udid: String) async throws
    func shutdown() async throws
    func erase() async throws
    func setSound(on: Bool) async throws
    func rotate() async throws
    func fold(angle: Double) async throws
    func press(_ button: SimulatorButton) async throws
    func set(_ setting: SimulatorSetting, value: String) async throws
    func screenshot(attachTo agent: AgentID?, imageSize: ImageSizePreset?) async throws -> SimulatorScreenshot
    /// The full-resolution capture behind a downscaled screenshot (#312).
    func fullScreenshot(_ full: SimulatorFullCapture) async throws -> Data
    func recover() async throws
}

extension SimulatorSession: SimulatorDeviceControl {
    public func fullScreenshot(_ full: SimulatorFullCapture) async throws -> Data {
        try await fullScreenshot(full, chunkBytes: SimulatorFullCapture.maxChunkBytes)
    }
}

/// The full-resolution capture is gone or isn't the PNG the daemon announced.
public struct FullScreenshotUnavailable: LocalizedError {
    public init() {}
    public var errorDescription: String? {
        String(localized: "The full-resolution screenshot is no longer available", bundle: #bundle)
    }
}

/// One simulator tab view's state (#290): the lease on the shared `SimulatorSession` for the shown device, this view's
/// stream (and remote lane decoder), the screenshot toast and its auto-dismiss, and the surface's actions. The view
/// calls `show(udid:)` on appear and when the tab's device changes, `hide()` on disappear (iOS: `appear`/`disappear` per
/// `Place`, #1266): no hold outlives the view.
@MainActor @Observable
public final class SimulatorTabController {
    /// What the tab needs from the window and the host, read when an action runs.
    public struct Hooks {
        /// `simulator.setTabDevice` for this tab (its refusal is the hook's to show).
        public var setDevice: @MainActor (String) async -> Void
        /// The session's core agent now (Attach to Message's target); nil without one.
        public var coreAgent: @MainActor () -> AgentID?
        /// Adds the committed screenshot to the agent's draft in this window; the draft's refusal comes back.
        public var attach: @MainActor (StoredAttachment, AgentID) -> String?
        /// The size Attach to Message commits the screenshot at (#271; nil: the full capture only).
        public var imageSize: @MainActor (AgentID) -> ImageSizePreset? = { _ in nil }
        /// The window's alert.
        public var report: @MainActor (String) -> Void
        /// The window's "Show device frame" toggle (#351, `SceneModel.setSimulatorShowsFrame`: kept in its scene state).
        public var setShowsFrame: @MainActor (Bool) -> Void = { _ in }
        /// Shows the agent's tab in this window once a screenshot landed in its draft (#394, `WorkspaceActions.revealAgent`).
        public var reveal: @MainActor (AgentID) async -> Void = { _ in }

        public init(setDevice: @escaping @MainActor (String) async -> Void, coreAgent: @escaping @MainActor () -> AgentID?,
                    attach: @escaping @MainActor (StoredAttachment, AgentID) -> String?,
                    imageSize: @escaping @MainActor (AgentID) -> ImageSizePreset? = { _ in nil },
                    report: @escaping @MainActor (String) -> Void, setShowsFrame: @escaping @MainActor (Bool) -> Void = { _ in },
                    reveal: @escaping @MainActor (AgentID) async -> Void = { _ in }) {
            self.setDevice = setDevice
            self.coreAgent = coreAgent
            self.attach = attach
            self.imageSize = imageSize
            self.report = report
            self.setShowsFrame = setShowsFrame
            self.reveal = reveal
        }
    }

    /// Before the toast closes on its own, restarted when an action on it ends.
    static let toastLifetime: Duration = .seconds(8)

    public let sessionID: SessionID
    public let isLocal: Bool
    public let toast = SimulatorScreenshotToastModel()
    public private(set) var lease: SessionLease<SimulatorSession>?
    public private(set) var stream: SimulatorStream?
    /// The remote lane's decoder, one per stream; nil on This Mac (the picture is the ring).
    public private(set) var decoder: LaneDecoder?
    /// Bumps per screenshot: the view flashes the picture.
    public private(set) var flashes = 0

    @ObservationIgnored private let registry: SimulatorSessionRegistry
    @ObservationIgnored private let source: @MainActor () -> (any SimulatorSource)?
    @ObservationIgnored private let hooks: Hooks
    @ObservationIgnored private let screenshots: any SimulatorScreenshotPlatform
    @ObservationIgnored private let control: @MainActor (SimulatorSession) -> any SimulatorDeviceControl
    @ObservationIgnored private let readFile: @Sendable (URL, _ expectedSize: Int) async throws -> Data
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var shownKey: SimulatorKey?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?
    /// Toast actions running (attach, save panel): the toast stays while any is.
    @ObservationIgnored private var toastBusy = 0

    /// `readFile`: This Mac's read of the daemon's full-resolution file (`isLocal` only; a remote host always fetches).
    public init(
        sessionID: SessionID, isLocal: Bool, registry: SimulatorSessionRegistry,
        source: @escaping @MainActor () -> (any SimulatorSource)?, hooks: Hooks,
        screenshots: any SimulatorScreenshotPlatform,
        control: @escaping @MainActor (SimulatorSession) -> any SimulatorDeviceControl = { $0 },
        readFile: @escaping @Sendable (URL, _ expectedSize: Int) async throws -> Data = { _, _ in throw FullScreenshotUnavailable() },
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
        self.readFile = readFile
        self.now = now
        self.sleep = sleep
    }

    /// The key this view holds (nil while hidden).
    public var heldKey: SimulatorKey? { lease == nil ? nil : shownKey }

    // MARK: Lifecycle

    /// Holds `udid`'s session and runs a stream over it. Another device releases the old key first; the same one
    /// already held does nothing.
    public func show(udid: String?) {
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
    public func hide() {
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

    /// Where the tab is drawn (#1266): its pane, and the full-screen cover over it. The pane disappears under the cover,
    /// so the hold follows both: the stream runs while either shows it (and `live`, the video grace), one stream all along.
    public enum Place: Hashable, Sendable { case pane, fullScreen }

    @ObservationIgnored private var places: Set<Place> = []

    public func appear(_ place: Place, udid: String?, live: Bool) {
        places.insert(place)
        update(udid: udid, live: live)
    }

    /// The last place leaving releases a turn later: the cover's disappear and the pane's appear may come in either order.
    public func disappear(_ place: Place) {
        places.remove(place)
        guard places.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, places.isEmpty else { return }
            hide()
        }
    }

    /// Another device, or the video grace changed: shown while a place shows it and the grace is live.
    public func update(udid: String?, live: Bool) {
        if live, !places.isEmpty { show(udid: udid) } else { hide() }
    }

    // MARK: Actions

    public var actions: SimulatorSurfaceActions {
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
            toastFullResolution: { [weak self] on in self?.setFullResolution(on) },
            fold: { [weak self] angle in self?.run { try await $0.fold(angle: angle) } },
            setShowsFrame: { [weak self] shows in self?.hooks.setShowsFrame(shows) },
            setSound: { [weak self] on in self?.run { try await $0.setSound(on: on) } }
        )
    }

    /// A device frame's PNG from the shown device's session (#351; cached there); nil without a lease.
    public func frameImage(for frame: SimulatorFrame) async -> Data? {
        guard let session = lease?.session else { return nil }
        return await session.frameImage(for: frame)
    }

    private var device: (any SimulatorDeviceControl)? { lease.map { control($0.session) } }

    /// Runs `work` on the device; a refusal shows in the window's alert.
    private func run(_ work: @escaping @MainActor (any SimulatorDeviceControl) async throws -> Void) {
        guard let device else { return }
        let report = hooks.report
        Task {
            do { try await work(device) } catch { report(ErrorMessage.text(for: error)) }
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
                    report(ErrorMessage.text(for: error))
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
            shot = try await device.screenshot(attachTo: nil, imageSize: nil)
        } catch {
            hooks.report(ErrorMessage.text(for: error))
            return
        }
        var saved: URL?
        if trigger == .saveToFile {
            do {
                saved = try screenshots.saveDirectly(shot.png, now: now())
            } catch {
                hooks.report(ErrorMessage.text(for: error))
                return
            }
        }
        screenshots.copy(shot.png)
        flashes += 1
        toast.show(png: shot.png, full: shot.full)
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
            update(id) { $0.attach = .failed(String(localized: "This session has no agent", bundle: #bundle)) }
            return
        }
        guard let device else { return }
        update(id) { $0.attach = .attaching }
        toastBusy += 1
        defer { endToastAction() }
        do {
            let size = hooks.imageSize(agent)
            let shot = try await device.screenshot(attachTo: agent, imageSize: size)
            guard let info = shot.attachment else {
                update(id) { $0.attach = .failed(String(localized: "The screenshot couldn't be attached", bundle: #bundle)) }
                return
            }
            let stored = StoredAttachment(info: info, source: shot.attachmentSource?.id, imageSize: shot.attachmentSource == nil ? nil : size)
            if let notice = hooks.attach(stored, agent) {
                update(id) { $0.attach = .failed(notice) }
                return
            }
            update(id) {
                $0.png = shot.png
                $0.full = shot.full
                $0.fullPNG = nil
                $0.useFull = false
                $0.fullState = .idle
                $0.attach = .attached
            }
            await hooks.reveal(agent)
        } catch {
            update(id) { $0.attach = .failed(ErrorMessage.text(for: error)) }
        }
    }

    /// Save…: the platform's chooser is prepared at the click (the Mac's panel takes the window the click came from).
    /// The clicked toast is taken and held busy now, so a lifetime ending or a new screenshot before the task runs
    /// changes nothing.
    func saveWithPanel() {
        let saver = screenshots.saver()
        guard let shown = toast.toast else { return }
        let stamp = now()
        toastBusy += 1
        Task { await save(shown, at: stamp, with: saver) }
    }

    /// `saveWithPanel()` with the current toast, awaitable (tests).
    func save() async {
        let saver = screenshots.saver()
        guard let shown = toast.toast else { return }
        toastBusy += 1
        await save(shown, at: now(), with: saver)
    }

    /// Runs the chooser for `shown` (already counted busy); the toast then names the file (a chooser that keeps no file
    /// of ours, the iOS share sheet, answers nil: the toast stays unsaved).
    private func save(_ shown: SimulatorScreenshotToastModel.Toast, at stamp: Date, with saver: SimulatorScreenshotSaver) async {
        defer { endToastAction() }
        do {
            guard let url = try await saver(shown.savePNG, stamp) else { return }
            update(shown.id) { $0.savedURL = url }
        } catch {
            hooks.report(ErrorMessage.text(for: error))
        }
    }

    /// The toast's full-resolution toggle: fire-and-forget `applyFullResolution`.
    func setFullResolution(_ on: Bool) {
        Task { await applyFullResolution(on) }
    }

    /// `setFullResolution`'s work, awaitable (tests). Turning it on copies the full PNG (read from the daemon's file on
    /// This Mac, fetched in chunks otherwise; kept once loaded), turning it off copies the inline one back. A failure
    /// leaves the inline image selected and says why on the toast.
    func applyFullResolution(_ on: Bool) async {
        guard let shown = toast.toast, let full = shown.full, shown.fullState != .loading else { return }
        let id = shown.id
        guard on else {
            update(id) {
                $0.useFull = false
                $0.fullState = .idle
            }
            screenshots.copy(shown.png)
            return
        }
        if let loaded = shown.fullPNG {
            update(id) { $0.useFull = true }
            screenshots.copy(loaded)
            return
        }
        guard let device else { return }
        update(id) { $0.fullState = .loading }
        toastBusy += 1
        defer { endToastAction() }
        do {
            let bytes = try await loadFull(full, device: device)
            guard toast.toast?.id == id else { return }
            update(id) {
                $0.fullPNG = bytes
                $0.useFull = true
                $0.fullState = .idle
            }
            screenshots.copy(bytes)
        } catch {
            update(id) {
                $0.useFull = false
                $0.fullState = .failed(ErrorMessage.text(for: error))
            }
        }
    }

    /// This Mac reads the daemon's file (falling back to one fetch when the path isn't ours to read); a remote host
    /// always fetches. The bytes must be the announced size and a PNG.
    private func loadFull(_ full: SimulatorFullCapture, device: any SimulatorDeviceControl) async throws -> Data {
        var bytes: Data
        if isLocal {
            do {
                // An empty path (a daemon that withholds it) is a read failure like any other.
                guard !full.path.isEmpty else { throw FullScreenshotUnavailable() }
                bytes = try await readFile(URL(fileURLWithPath: full.path), full.size)
            } catch {
                bytes = try await device.fullScreenshot(full)
            }
        } else {
            bytes = try await device.fullScreenshot(full)
        }
        guard bytes.count == full.size, bytes.starts(with: Self.pngSignature) else { throw FullScreenshotUnavailable() }
        return bytes
    }

    private static let pngSignature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Reveal in Finder: the saved file (always on this device).
    func reveal() {
        guard let url = toast.toast?.savedURL, SimulatorScreenshotFlow.canReveal(saved: url) else { return }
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
