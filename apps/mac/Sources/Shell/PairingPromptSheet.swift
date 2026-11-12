import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Which of This Mac's pairing requests the app prompts for, and in which window. Pure, so the rules are testable:
/// a pairing the person decided here never shows again, one they set aside ("Not Now") shows again only from its
/// notification, and exactly one window shows the prompt: one that can present it (no other sheet, alert or dialog
/// up), the active one first. With no such window the prompt can't be on screen, and its notification says so.
struct PairingPromptState: Equatable, Sendable {
    /// Set aside with "Not Now".
    private(set) var dismissed: Set<String> = []
    /// Approved or denied from this app: a late notice or status for it never prompts again.
    private(set) var decided: Set<String> = []
    /// Expired while This Mac was disconnected (no result will come until it reconnects): hidden for good.
    private(set) var lapsed: Set<String> = []
    /// The window that shows the prompt; nil while no window can.
    private(set) var owner: UUID?
    /// The window that reported itself active last (nil once it reports it isn't).
    private(set) var active: UUID?
    /// Open windows, in the order they reported.
    private var windows: [UUID] = []
    /// Open windows that are presenting something the prompt can't interrupt.
    private var busy: Set<UUID> = []

    func visible(_ pending: PairingInfo?) -> PairingInfo? {
        guard let pending, !dismissed.contains(pending.id), !decided.contains(pending.id),
              !lapsed.contains(pending.id) else { return nil }
        return pending
    }

    func prompt(_ pending: PairingInfo?, for window: UUID) -> PairingInfo? {
        owner == window ? visible(pending) : nil
    }

    /// Whether the person can't see the prompt for `pending` right now: the app is in the background, or no window
    /// can present it, or the one that can isn't the active window (another window, or Settings, is in front).
    func needsNotification(_ pending: PairingInfo?, appActive: Bool) -> Bool {
        guard visible(pending) != nil else { return false }
        guard appActive, let owner else { return true }
        return owner != active
    }

    /// A window reported whether it is the active one and whether it can present the prompt (it isn't showing
    /// another sheet, alert or dialog, or it is already showing the prompt).
    mutating func windowChanged(_ window: UUID, active isActive: Bool, canPresent: Bool = true) {
        if !windows.contains(window) { windows.append(window) }
        if isActive { active = window } else if active == window { active = nil }
        if canPresent { busy.remove(window) } else { busy.insert(window) }
        assignOwner()
    }

    mutating func windowClosed(_ window: UUID) {
        windows.removeAll { $0 == window }
        busy.remove(window)
        if active == window { active = nil }
        assignOwner()
    }

    /// The active window if it can present; else the current owner while it still can; else the window that reported
    /// last among those that can (the app was launched in the background, or the owner closed or got busy).
    private mutating func assignOwner() {
        let free = windows.filter { !busy.contains($0) }
        if let active, free.contains(active) {
            owner = active
        } else if let owner, free.contains(owner) {
            return
        } else {
            owner = free.last
        }
    }

    mutating func dismiss(_ id: String) { dismissed.insert(id) }
    mutating func decide(_ id: String) { decided.insert(id) }
    mutating func lapse(_ id: String) { lapsed.insert(id) }
    /// The person asked for it again (its notification): shown again unless already decided.
    mutating func reopen(_ id: String) { dismissed.remove(id) }
}

/// One pairing request's prompt: approve or deny it on This Mac's daemon. A failure stays on the sheet (never an
/// alert, never swallowed); the sheet goes when the daemon's pending pairing does. Return = Deny, Approve takes a
/// click (#524, like the other approval sheets), and the buttons arm `armDelay` after the sheet appears.
@MainActor @Observable
final class PairingPromptModel {
    /// How long after the sheet appears Approve and Deny (the default button) wait before they work.
    static let armDelay: TimeInterval = 1

    let info: PairingInfo
    private(set) var isWorking = false
    private(set) var errorMessage: String?
    /// When the sheet last appeared (every presentation, in any window, arms again); nil until it has.
    private(set) var shownAt: Date?

    @ObservationIgnored private let isConnected: @MainActor () -> Bool
    @ObservationIgnored private let approveAction: @MainActor (String) async throws -> Void
    @ObservationIgnored private let denyAction: @MainActor (String) async throws -> Void
    @ObservationIgnored private let decided: @MainActor (String) -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    init(
        info: PairingInfo,
        isConnected: @escaping @MainActor () -> Bool,
        approve: @escaping @MainActor (String) async throws -> Void,
        deny: @escaping @MainActor (String) async throws -> Void,
        decided: @escaping @MainActor (String) -> Void,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.info = info
        self.isConnected = isConnected
        approveAction = approve
        denyAction = deny
        self.decided = decided
        self.now = now
    }

    /// The sheet appeared: the buttons arm `armDelay` from now.
    func markShown(at date: Date? = nil) { shownAt = date ?? now() }

    /// Whether `armDelay` has passed since the sheet appeared.
    func isArmed(now: Date) -> Bool {
        guard let shownAt else { return false }
        return now >= shownAt.addingTimeInterval(Self.armDelay)
    }

    /// Approve and Deny are on once armed, while This Mac is connected, nothing is under way and the request hasn't
    /// expired.
    func canAct(now: Date) -> Bool {
        isArmed(now: now) && isConnected() && !isWorking && now < info.expiresAt
    }

    /// Expired while This Mac is disconnected: no result can arrive until it reconnects, so the prompt goes now.
    func hasLapsed(now: Date) -> Bool {
        !isConnected() && now >= info.expiresAt
    }

    func approve() async { await run(approveAction) }
    func deny() async { await run(denyAction) }

    private func run(_ action: @MainActor (String) async throws -> Void) async {
        guard isArmed(now: now()), isConnected(), !isWorking else { return }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await action(info.id)
            decided(info.id)
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    static func title(for info: PairingInfo) -> String {
        // The daemon already sanitized the name (`DeviceName.sanitized`).
        if let name = info.deviceName { return String(localized: "\(name) wants to pair") }
        return String(localized: "A device wants to pair")
    }

    /// "Expires in m:ss", rounded up to the second, or "Expired".
    static func countdown(until expiry: Date, now: Date) -> String {
        let seconds = Int(expiry.timeIntervalSince(now).rounded(.up))
        guard seconds > 0 else { return String(localized: "Expired") }
        let left = String(format: "%d:%02d", seconds / 60, seconds % 60)
        return String(localized: "Expires in \(left)")
    }

    /// Never presents the code as proof of who is asking (#162).
    static let warning = String(localized: """
        A paired device has full control of this Mac's agents, terminals and files. Approve only a device you \
        recognise and only if this code matches the one on it. The code is a check, not a guarantee.
        """)
}

/// The prompt for a device asking to pair with this Mac, shown on the active window whatever host it shows.
struct PairingPromptSheet: View {
    let model: PairingPromptModel
    /// "Not Now": hides the prompt for this request (its notification brings it back).
    let onDismiss: () -> Void
    /// The request expired while This Mac was disconnected: hides the prompt for good.
    let onLapse: () -> Void

    var body: some View {
        // Twice a second: the countdown, the arming and the lapse all follow the clock.
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let canAct = model.canAct(now: context.date)
            let armed = model.isArmed(now: context.date)
            let lapsed = model.hasLapsed(now: context.date)
            VStack(alignment: .leading, spacing: Spacing.l) {
                Text(verbatim: PairingPromptModel.title(for: model.info))
                    .font(.title2.weight(.semibold))
                    .accessibilityIdentifier("pairing-prompt-title")
                Text(verbatim: model.info.code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("pairing-prompt-code")
                    .accessibilityValue(model.info.code)
                Text(verbatim: PairingPromptModel.countdown(until: model.info.expiresAt, now: context.date))
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("pairing-prompt-expiry")
                Text(verbatim: PairingPromptModel.warning)
                    .fixedSize(horizontal: false, vertical: true)
                if let message = model.errorMessage {
                    Text(verbatim: message)
                        .foregroundStyle(.statusError)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("pairing-prompt-error")
                }
                HStack {
                    Button("Not Now") { onDismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("pairing-not-now")
                    Spacer()
                    if model.isWorking { ProgressView().controlSize(.small) }
                    Button("Deny", role: .destructive) { Task { await model.deny() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canAct)
                        .accessibilityIdentifier("pairing-deny")
                    // Never the default: someone typing as an unsolicited request pops up would pair a device.
                    Button("Approve") { Task { await model.approve() } }
                        .disabled(!canAct)
                        .accessibilityIdentifier("pairing-approve")
                }
                Text("Check the code before you choose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    // Kept in the layout, so nothing moves once the buttons arm.
                    .opacity(armed ? 0 : 1)
                    .accessibilityHidden(armed)
                    .accessibilityIdentifier("pairing-arming-hint")
            }
            .onChange(of: lapsed, initial: true) { _, lapsed in if lapsed { onLapse() } }
        }
        // Every presentation arms again (the prompt can move to another window).
        .onAppear { model.markShown() }
        .padding(Spacing.xl)
        .frame(width: 420)
    }
}
