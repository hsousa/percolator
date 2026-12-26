import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

// Everything the simulator tab's views decide (#290), pure so it is tested; the views only lay it out. AppKit-free.

/// The device button's text: the device's name and runtime, or why there is none.
public struct SimulatorDeviceLabel: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    /// The name as the daemon sent it, for speech and the tooltip; nil = `title`.
    public var fullTitle: String?

    public init(title: String, subtitle: String?, fullTitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.fullTitle = fullTitle
    }

    /// `hasUDID` = the tab names a device; with no listed device that one is gone ("Unavailable Simulator").
    public static func make(_ device: SimulatorDevice?, hasUDID: Bool) -> SimulatorDeviceLabel {
        if let device {
            let row = SimulatorDeviceRow(device)
            return SimulatorDeviceLabel(title: row.title, subtitle: device.runtime, fullTitle: row.title == device.name ? nil : device.name)
        }
        let title = hasUDID ? String(localized: "Unavailable Simulator", bundle: #bundle)
                            : String(localized: "Choose Simulator", bundle: #bundle)
        return SimulatorDeviceLabel(title: title, subtitle: nil)
    }
}

/// One device's row in the picker: the device and its runtime on the title line; whose it is (the session's name, else
/// its checkout, then the project) on the subtitle. A device xcslot named (`checkout` set) drops its
/// `ptr-<project>-<checkout>-` prefix (#1319). The session's own devices carry no subtitle: their section says whose
/// they are. Pure.
public struct SimulatorDeviceRow: Equatable, Sendable {
    public let title: String
    public let runtime: String
    /// "Session · Project" (a session the daemon doesn't know falls back to its checkout); nil for the session's own
    /// devices or when nothing is known.
    public let context: String?
    /// The same parts, for speech: "ptr-01, Table For Four".
    public let spokenContext: String?

    public init(_ device: SimulatorDevice) {
        title = SlotSimulatorPresentation.shortName(device.name, checkout: device.checkout)
        runtime = device.runtime
        func text(_ value: String?) -> String? {
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        let parts = device.ownedBySession == true ? [] : [text(device.sessionName) ?? text(device.checkout), text(device.project)].compactMap(\.self)
        context = parts.isEmpty ? nil : parts.joined(separator: " · ")
        spokenContext = parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

/// The device picker: the session's own devices first, then booted (and booting) ones, the rest below (a click boots
/// a device that isn't up); the current device's Shut Down / Erase gates.
public struct SimulatorPickerSections: Equatable, Sendable {
    public enum Pick: Equatable, Sendable { case select(String), bootAndSelect(String) }

    /// The session's own devices (`ownedBySession`), list order kept; empty: no such section.
    public var session: [SimulatorDevice]
    /// Not the session's own, `.booted`/`.booting`, list order kept.
    public var booted: [SimulatorDevice]
    /// The other devices that aren't up (click boots).
    public var available: [SimulatorDevice]
    /// The current device is booted or booting.
    public var canShutDown: Bool
    /// The current device is `.shutdown` (the daemon refuses others).
    public var canErase: Bool
    /// The daemon's device list failed (`SimulatorSession.listProblem`, #1477): shown above the rows, or instead of
    /// "No iOS simulators" when there are none.
    public var listProblem: String?

    public static func make(devices: [SimulatorDevice], current: String?, listProblem: String? = nil) -> SimulatorPickerSections {
        let state = current.flatMap { udid in devices.first { $0.udid == udid }?.state }
        let others = devices.filter { $0.ownedBySession != true }
        return SimulatorPickerSections(
            session: devices.filter { $0.ownedBySession == true },
            booted: others.filter { isUp($0.state) }, available: others.filter { !isUp($0.state) },
            canShutDown: state.map(isUp) ?? false, canErase: state == .shutdown, listProblem: listProblem)
    }

    /// No device rows at all.
    public var isEmpty: Bool { session.isEmpty && booted.isEmpty && available.isEmpty }

    public static func pick(_ device: SimulatorDevice) -> Pick {
        isUp(device.state) ? .select(device.udid) : .bootAndSelect(device.udid)
    }

    private static func isUp(_ state: SimulatorBootState) -> Bool { state == .booted || state == .booting }
}

/// The tab toolbar's enabled buttons.
public struct SimulatorToolbarState: Equatable, Sendable {
    public var home, lock, rotate, screenshot, controls: Bool
    /// The device has two screens (`SimulatorDeviceState.foldable == true`): the bottom bar shows the poses and hinge.
    public var foldable: Bool
    /// The device has a pointer of its own the mouse can drive (an iPad): the Mac's bottom bar shows Pointer.
    public var pointer: Bool
    /// The pose buttons and hinge are enabled: the worker runs and advertises `fold`.
    public var pose: Bool
    /// The hinge the daemon reports (nil = unknown).
    public var hinge: Double?
    /// Set while a test run that mutes holds the device (#1612): the speaker button shows.
    public var sound: SimulatorSound?

    public init(home: Bool, lock: Bool, rotate: Bool, screenshot: Bool, controls: Bool,
                foldable: Bool = false, pose: Bool = false, hinge: Double? = nil, pointer: Bool = false, sound: SimulatorSound? = nil) {
        self.home = home; self.lock = lock; self.rotate = rotate; self.screenshot = screenshot; self.controls = controls
        self.foldable = foldable; self.pose = pose; self.hinge = hinge; self.pointer = pointer
        self.sound = sound
    }

    /// Booted + attached + worker running: home/lock need "hid", rotate needs "rotation", pose needs "fold" on a foldable.
    /// Screenshot (simctl) and controls need booted only. A fused worker disables home/lock/rotate/pose (toolbar stays;
    /// Recover shows over the picture); the poses stay visible on a foldable whatever the worker does.
    public static func make(device: SimulatorDevice?, state: SimulatorDeviceState?, attached: Bool) -> SimulatorToolbarState {
        let booted = device?.state == .booted
        let worker = booted && attached && state?.status == .running
        let capabilities = Set(worker ? state?.capabilities ?? [] : [])
        let foldable = state?.foldable == true
        return SimulatorToolbarState(
            home: capabilities.contains("hid"), lock: capabilities.contains("hid"), rotate: capabilities.contains("rotation"),
            screenshot: booted, controls: booted,
            foldable: foldable, pose: foldable && capabilities.contains("fold"), hinge: foldable ? state?.hinge : nil,
            pointer: capabilities.contains("hid") && capabilities.contains("pointer"), sound: booted ? state?.sound : nil)
    }
}

/// The speaker button (#1612; Mac toolbar, iOS ⋯): its symbol says how the device sounds now, its title what a press does.
struct SimulatorSoundButton: Equatable {
    static let id = "simulator-sound"
    let sound: SimulatorSound

    var systemImage: String { sound == .muted ? "speaker.slash" : "speaker.wave.2" }
    /// What a press asks for.
    var turnsOn: Bool { sound == .muted }
    var title: String {
        turnsOn ? String(localized: "Turn Sound On", bundle: #bundle) : String(localized: "Mute", bundle: #bundle)
    }
    var help: String {
        turnsOn ? String(localized: "Muted while a test run uses this simulator. Click to hear this run.", bundle: #bundle)
            : String(localized: "Sound is on until this test run ends. Click to mute it.", bundle: #bundle)
    }
}

/// The poses the bottom bar offers (Closed 0, Half Open 90, Open 180) and the slider's helpers.
public enum SimulatorPose: CaseIterable, Sendable, Equatable {
    case closed, half, open

    public var angle: Double {
        switch self {
        case .closed: 0
        case .half: 90
        case .open: 180
        }
    }

    public var identifier: String {
        switch self {
        case .closed: "simulator-pose-closed"
        case .half: "simulator-pose-half"
        case .open: "simulator-pose-open"
        }
    }

    /// The pose the hinge sits on (within 1 degree), else nil.
    public static func nearest(hinge: Double?) -> SimulatorPose? {
        guard let hinge, hinge.isFinite else { return nil }
        return allCases.first { abs($0.angle - hinge) <= 1 }
    }

    /// The pose's SF Symbol (portrait, split, plain landscape rectangle).
    public var systemImage: String {
        switch self {
        case .closed: "rectangle.portrait"
        case .half: "rectangle.split.2x1"
        case .open: "rectangle"
        }
    }

    /// A slider value kept in 0...180; NaN falls back to open; `-0` becomes `0` (`+ 0`).
    public static func clamp(_ angle: Double) -> Double {
        guard !angle.isNaN else { return 180 }
        return min(180, max(0, angle)) + 0
    }

    /// Whole degrees ("90°"); nil or non-finite → "–".
    public static func readout(_ hinge: Double?) -> String {
        guard let hinge, hinge.isFinite else { return "–" }
        return "\(Int(clamp(hinge).rounded()))°"
    }
}

/// The Pose slider's one local value: the angle of a gesture not yet sent (a drag until release, keyboard/VoiceOver steps
/// until their debounce fires). Shown while pending; otherwise the slider shows the daemon's hinge, so a refused fold
/// (hinge unchanged) puts it back where the device is. One `commit` per gesture sends one fold.
public struct SimulatorPoseSlider: Equatable, Sendable {
    public private(set) var pending: Double?
    public private(set) var dragging = false

    public init() {}

    /// The angle the slider and readout show: the pending value, else `clamp(hinge ?? 180)` (NaN → 180).
    public func displayed(hinge: Double?) -> Double {
        SimulatorPose.clamp(pending ?? hinge ?? 180)
    }

    /// A drag started (`onEditingChanged(true)`): its changes wait for the release.
    public mutating func begin() { dragging = true }

    /// The slider's value changed. True when no drag holds it (a keyboard or accessibility step): the caller debounces
    /// and then commits.
    public mutating func change(_ angle: Double) -> Bool {
        pending = SimulatorPose.clamp(angle)
        return !dragging
    }

    /// The gesture ended (release or debounce): the angle to send once (nil when nothing changed); the slider follows the
    /// hinge again.
    public mutating func commit() -> Double? {
        defer { pending = nil; dragging = false }
        return pending
    }

    /// Drops any pending value without sending (a pose button was chosen).
    public mutating func reset() { self = SimulatorPoseSlider() }
}

/// How the top bar (device button, Screenshot, Controls) fits its width. `wide`: the device button shows name + runtime.
/// `compact`: only its glyph and a truncated name (full name in the tooltip and a11y label). Compact needs ~160 pt, so
/// nothing passes a pane edge at any width down to ~200 pt (the side region is ~229 pt on a 1024 pt window).
public enum SimulatorToolbarLayout: Equatable, Sendable {
    case wide, compact

    /// The toolbar width (pane width less a docked panel) from which the wide layout fits, for every device.
    public static let wideMinWidth: Double = 360

    /// Non-finite or narrower than `wideMinWidth` → compact.
    public static func make(width: Double) -> SimulatorToolbarLayout {
        width.isFinite && width >= wideMinWidth ? .wide : .compact
    }

    /// The width the toolbar gets in a pane `paneWidth` wide: a docked panel (and its divider) takes its share.
    public static func toolbarWidth(paneWidth: Double, docked: Bool, dockedWidth: Double) -> Double {
        docked ? paneWidth - dockedWidth - 1 : paneWidth
    }
}

/// How the bottom bar (Home, Lock, Rotate, poses + hinge) fits its width. `wide`: labels and the inline hinge slider,
/// only on a foldable. `compact`: icons only; the hinge sits in a popover (none on a single-screen device).
public enum SimulatorBottomBarLayout: Equatable, Sendable {
    case wide, compact

    /// The width from which a foldable's bottom bar fits labels plus the inline slider. The bar is `.fixedSize()` (never
    /// truncates or wraps), so this threshold is sized for the English pose titles; longer localized titles can make the
    /// wide bar overrun a pane just above it.
    public static let foldableWideMinWidth: Double = 600

    /// Wide only for a foldable at a finite width of at least `foldableWideMinWidth`; everything else compact.
    public static func make(width: Double, foldable: Bool) -> SimulatorBottomBarLayout {
        foldable && width.isFinite && width >= foldableWideMinWidth ? .wide : .compact
    }
}

/// The controls panel: its sections, docked vs sheet, and the values it sends (`simulator.control` strings).
public struct SimulatorControlsModel: Equatable, Sendable {
    public enum Section: Equatable, Sendable { case display, accessibility, accessibilityUnavailable(reason: String), environment }
    public enum Presentation: Equatable, Sendable { case docked, sheet }

    /// The display section's rows, in order. `deviceFrame` (#351) is client-local ("Show device frame", the host's scene
    /// state through `SimulatorSurfaceActions.setShowsFrame`), never a `SimulatorSetting` sent to the daemon.
    public enum DisplayRow: Equatable, Sendable, CaseIterable {
        case appearance, textSize, increaseContrast, deviceFrame

        public var identifier: String {
            switch self {
            case .appearance: "simulator-control-appearance"
            case .textSize: "simulator-control-content-size"
            case .increaseContrast: "simulator-control-increase-contrast"
            case .deviceFrame: "simulator-frame-toggle"
            }
        }

        /// The device's setting it shows and sends; nil = client-local.
        public var setting: SimulatorSetting? {
            switch self {
            case .appearance: .appearance
            case .textSize: .contentSize
            case .increaseContrast: .increaseContrast
            case .deviceFrame: nil
            }
        }
    }

    public static let displayRows = DisplayRow.allCases

    public var sections: [Section]

    public static let dockedMinWidth: Double = 640
    public static var defaultAXReason: String {
        String(localized: "Accessibility settings need Xcode and the iOS Simulator SDK.", bundle: #bundle)
    }
    /// simctl content-size categories, smallest first.
    public static let contentSizes = [
        "extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
        "accessibility-medium", "accessibility-large", "accessibility-extra-large", "accessibility-extra-extra-large",
        "accessibility-extra-extra-extra-large",
    ]
    public static let colorFilters = ["none", "grayscale", "protanopia", "deuteranopia", "tritanopia"]

    /// Accessibility needs the worker's `axSettings` capability; without it the section says why (the helper's
    /// `axReason`, else `defaultAXReason`).
    public static func make(state: SimulatorDeviceState?) -> SimulatorControlsModel {
        let accessibility: Section
        if state?.capabilities.contains("axSettings") == true {
            accessibility = .accessibility
        } else {
            let reason = state?.axReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            accessibility = .accessibilityUnavailable(reason: reason.isEmpty ? defaultAXReason : reason)
        }
        return SimulatorControlsModel(sections: [.display, accessibility, .environment])
    }

    /// `>= dockedMinWidth` → docked beside the picture; narrower (or unmeasured) → a sheet.
    public static func presentation(width: Double) -> Presentation { width >= dockedMinWidth ? .docked : .sheet }

    public static func isOn(_ value: String?) -> Bool { value == "on" }
    public static func value(_ on: Bool) -> String { on ? "on" : "off" }

    /// "lat, lon" typed by the person → the wire's "lat,lon"; nil unless both are plain decimals (ASCII digits, optional
    /// sign and fraction) within ±90 / ±180.
    public static func location(from text: String) -> String? {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = decimal(parts[0]), let lon = decimal(parts[1]),
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return parts[0] + "," + parts[1]
    }

    private static func decimal(_ text: String) -> Double? {
        guard text.wholeMatch(of: /[+-]?[0-9]{1,3}(\.[0-9]{1,15})?/) != nil else { return nil }
        return Double(text)
    }
}

/// What covers the picture. Priority: unavailable > fused > notBooted > attachFailed > decodeFailed > elsewhere >
/// connecting (waiting/loading/reconnecting) > noPicture.
public enum SimulatorOverlay: Equatable, Sendable {
    case none, connecting, notBooted, noPicture
    /// The worker fused: Recover.
    case fused
    /// The attach was refused (`SimulatorSession.attachError`): Recover with the daemon's message.
    case attachFailed(String)
    /// The lane's H.264 retry failed too: Retry (`SimulatorStream.retry`).
    case decodeFailed
    /// Another view of this connection took the stream: Show Here (`retry`).
    case elsewhere
    case unavailable(String)

    public static func make(
        phase: SimulatorSession.Phase, device: SimulatorDevice?, deviceState: SimulatorDeviceState?,
        mode: SimulatorStream.Mode, decode: SimulatorStream.Decode, attachError: String? = nil
    ) -> SimulatorOverlay {
        if case .unavailable(let message) = phase { return .unavailable(message) }
        if deviceState?.status == .fused { return .fused }
        // No device listed once the state arrived (none chosen, or gone) reads as not booted; while loading, connecting.
        if let device { if device.state != .booted { return .notBooted } } else if phase == .live { return .notBooted }
        if let attachError { return .attachFailed(attachError) }
        switch decode {
        case .failed: return .decodeFailed
        case .elsewhere: return .elsewhere
        case .ok, .retryingH264: break
        }
        if phase != .live || mode == .waiting { return .connecting }
        if mode == .noPicture { return .noPicture }
        return .none
    }
}

/// Screenshot button rules: click copies + shows the toast, Option-click saves a file (the daemon's name).
public enum SimulatorScreenshotFlow {
    public enum Trigger: Equatable, Sendable { case copyAndToast, saveToFile }

    public static func trigger(optionDown: Bool) -> Trigger { optionDown ? .saveToFile : .copyAndToast }

    /// "Simulator yyyy-MM-dd at HH.mm.ss.png" in `calendar`'s time zone (the daemon's name for a saved screenshot).
    public static func fileName(at date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        return "Simulator \(String(format: "%04d", parts.year ?? 0))-\(two(parts.month))-\(two(parts.day)) "
            + "at \(two(parts.hour)).\(two(parts.minute)).\(two(parts.second)).png"
    }

    /// Reveal in Finder once saved: the file is always on this Mac (Save… and Option-click write here, whichever host
    /// captured it).
    public static func canReveal(saved: URL?) -> Bool { saved != nil }

    /// The toast's line once a file is written (#392): `Saved “<name>” to <folder>` (Finder's localized folder name).
    public static func savedText(_ url: URL) -> String {
        let folder = FileManager.default.displayName(atPath: url.deletingLastPathComponent().path)
        return String(localized: "Saved “\(url.lastPathComponent)” to \(folder)", bundle: #bundle)
    }
}

/// The screenshot toast: one at a time, a new screenshot replaces it (new id, fresh state).
@MainActor @Observable
public final class SimulatorScreenshotToastModel {
    public enum Attach: Equatable, Sendable { case idle, attaching, attached, failed(String) }

    /// The full-resolution fetch behind the toast's toggle.
    public enum FullState: Equatable, Sendable { case idle, loading, failed(String) }

    public struct Toast: Equatable, Identifiable, Sendable {
        public let id: UUID
        /// The inline PNG: the thumbnail always decodes this, never `fullPNG`.
        public var png: Data
        public var savedURL: URL?
        public var attach: Attach
        /// The daemon's full-resolution capture; nil = the inline image is the original (no toggle).
        public var full: SimulatorFullCapture?
        /// The loaded full-resolution bytes.
        public var fullPNG: Data?
        public var fullState: FullState
        /// The toggle is on (Save…/clipboard use `fullPNG` once loaded).
        public var useFull: Bool

        public init(id: UUID = UUID(), png: Data, savedURL: URL? = nil, attach: Attach = .idle,
                    full: SimulatorFullCapture? = nil, fullPNG: Data? = nil, fullState: FullState = .idle,
                    useFull: Bool = false) {
            self.id = id; self.png = png; self.savedURL = savedURL; self.attach = attach
            self.full = full; self.fullPNG = fullPNG; self.fullState = fullState; self.useFull = useFull
        }

        /// What Save… and the clipboard use: the full bytes only when the toggle is on and they loaded.
        public var savePNG: Data { useFull ? (fullPNG ?? png) : png }
    }

    public private(set) var toast: Toast?

    public init() {}

    public func show(png: Data, full: SimulatorFullCapture? = nil) { toast = Toast(png: png, full: full) }

    /// Changes the shown toast; nothing when none shows.
    public func update(_ change: (inout Toast) -> Void) {
        guard var current = toast else { return }
        change(&current)
        toast = current
    }

    public func dismiss() { toast = nil }
}

/// The toast's "Full resolution" toggle rules (pure).
enum SimulatorToastFullResolution {
    /// Offered only when the daemon holds a full-resolution capture.
    static func isOffered(_ toast: SimulatorScreenshotToastModel.Toast) -> Bool { toast.full != nil }
    static func errorText(_ toast: SimulatorScreenshotToastModel.Toast) -> String? {
        if case .failed(let message) = toast.fullState { return message }
        return nil
    }
}
