#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// Where Copy writes (message Copy; the Mac app's Files Copy Path too). A value with a closure (not a protocol) so the environment default is `Sendable`; tests record.
public struct MessagePasteboard: Sendable {
    private let write: @MainActor @Sendable (String) -> Void

    public init(write: @escaping @MainActor @Sendable (String) -> Void) { self.write = write }

    @MainActor public func setString(_ string: String) { write(string) }

    #if os(macOS)
    public static let system = named(.general)

    /// Writes plain text to the pasteboard of this name (tests use a private one, never the person's clipboard).
    public static func named(_ name: NSPasteboard.Name) -> MessagePasteboard {
        MessagePasteboard { string in
            let pasteboard = NSPasteboard(name: name)
            pasteboard.clearContents()
            pasteboard.setString(string, forType: .string)
        }
    }
    #else
    public static let system = MessagePasteboard { UIPasteboard.general.string = $0 }
    #endif
}

/// A button's brief confirmation (message toolbar, code block header): `show(id)` sets `shown` for `duration`, a new
/// show restarts the timer, `reset()` (the view disappearing: transcript cells are reused) clears it at once. A view owns
/// one as `@State`.
@MainActor @Observable final class ConfirmationFlash {
    private(set) var shown: String?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let duration: Duration
    /// Told after `shown` changes (an AppKit view, which observes nothing: a drawn code block's Copy).
    @ObservationIgnored var onChange: (@MainActor () -> Void)?

    init(clock: any Clock<Duration> = ContinuousClock(), duration: Duration = ConfirmationFlash.duration) {
        self.clock = clock
        self.duration = duration
    }

    func show(_ id: String, animation: Animation?) {
        withAnimation(animation) { shown = id }
        onChange?()
        timer?.cancel()
        timer = Task { [clock, duration] in
            try? await clock.sleep(for: duration)
            guard !Task.isCancelled else { return }
            withAnimation(animation) { self.shown = nil }
            self.onChange?()
        }
    }

    /// Nothing shown: nothing changes, so `onChange` stays quiet (drawn cells reset their spare buttons on each placement,
    /// every step of a resize: #1696).
    func reset() {
        timer?.cancel()
        timer = nil
        guard shown != nil else { return }
        shown = nil
        onChange?()
    }

    /// 1.5 s, or the `PercolatorMessageConfirmationSeconds` default when positive (UI tests pass it as a launch argument:
    /// XCUITest's post-click idle wait can outlast 1.5 s and miss the flash).
    nonisolated static var duration: Duration { duration(in: .standard) }

    nonisolated static func duration(in defaults: UserDefaults) -> Duration {
        let seconds = defaults.double(forKey: "PercolatorMessageConfirmationSeconds")
        return seconds > 0 ? .seconds(seconds) : .milliseconds(1500)
    }
}

/// What the host supplies to message actions. Later actions add optional closures (nil hides the action); the
/// transcript table hands it to its chrome overlay (a hosting root of its own).
public struct MessageActionContext: Sendable {
    public var pasteboard: MessagePasteboard
    /// Read Aloud's speaker; nil hides the action.
    public var reader: MessageReader?
    /// A queued message's Edit, Cancel and Send now; nil hides them.
    public var queue: QueueActions?
    /// Fork from Here on a finished turn's last reply; nil hides it (the provider can't fork, or the host offers none).
    public var fork: ForkAction?

    public init(
        pasteboard: MessagePasteboard = .system, reader: MessageReader? = nil, queue: QueueActions? = nil, fork: ForkAction? = nil
    ) {
        self.pasteboard = pasteboard
        self.reader = reader
        self.queue = queue
        self.fork = fork
    }
}

/// What the host does for Fork from Here (#147): `perform` gets the reply's target (its `messageID`). Closures can't be
/// compared, so the host bumps `revision` whenever what Fork means changes (the agent's turn starts or ends): the
/// transcript table refreshes its cells when it does. The action appearing or disappearing (provider
/// capability) is covered by the context's nil vs non-nil `fork`; `revision` bumps when a turn starts or ends.
public struct ForkAction: Sendable {
    public var perform: @MainActor @Sendable (MessageTarget) -> Void
    public var revision: Int

    public init(perform: @escaping @MainActor @Sendable (MessageTarget) -> Void, revision: Int) {
        self.perform = perform
        self.revision = revision
    }
}

/// What the host does for a queued message's actions; each closure gets the `QueuedPrompt` id. Closures can't be
/// compared, so the host bumps `revision` whenever `canEdit`, `deliversNow`, `locked` (or a closure's meaning) changes: the transcript
/// table refreshes its cells (each a hosting root of its own) when it does.
public struct QueueActions: Sendable {
    /// Starts it now, interrupting a running turn.
    public var sendNow: @MainActor @Sendable (String) -> Void
    /// Sends it into the running turn (#1512); offered while `deliversNow`.
    public var deliver: @MainActor @Sendable (String) -> Void = { _ in }
    /// The running turn takes messages.
    public var deliversNow = false
    public var cancel: @MainActor @Sendable (String) -> Void
    public var edit: @MainActor @Sendable (String) -> Void
    /// False while the composer holds text: Edit would overwrite the draft, so it shows disabled.
    public var canEdit: Bool
    /// Why nothing can be sent (the composer's own reason): its provider can't run on the host (#235). Send now and Edit show
    /// disabled with that reason; Cancel still works. Nil while sending works.
    public var locked: ComposerDisabledReason?
    public var revision: Int
    /// False where no composer can take the text back: Edit isn't listed.
    public var offersEdit = true

    public init(
        sendNow: @escaping @MainActor @Sendable (String) -> Void, cancel: @escaping @MainActor @Sendable (String) -> Void,
        edit: @escaping @MainActor @Sendable (String) -> Void, canEdit: Bool, locked: ComposerDisabledReason? = nil, revision: Int
    ) {
        self.sendNow = sendNow
        self.cancel = cancel
        self.edit = edit
        self.canEdit = canEdit
        self.locked = locked
        self.revision = revision
    }
}

/// Plain keys rather than `@Entry` (see `TaskEnvironment.swift`).
private struct MessageActionContextKey: EnvironmentKey {
    static var defaultValue: MessageActionContext { MessageActionContext() }
}

private struct MessageActionsEnabledKey: EnvironmentKey {
    static var defaultValue: Bool { false }
}

extension EnvironmentValues {
    public var messageActionContext: MessageActionContext {
        get { self[MessageActionContextKey.self] }
        set { self[MessageActionContextKey.self] = newValue }
    }

    /// True for the transcript's top-level rows only: a host sets it, `SubagentBlock` clears it for nested rows.
    var messageActionsEnabled: Bool {
        get { self[MessageActionsEnabledKey.self] }
        set { self[MessageActionsEnabledKey.self] = newValue }
    }
}
