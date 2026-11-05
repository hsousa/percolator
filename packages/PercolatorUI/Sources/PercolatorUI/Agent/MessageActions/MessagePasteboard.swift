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

/// What the host supplies to message actions. Later actions add optional closures (nil hides the action); a cell is a
/// hosting root of its own, so a field without a usable default must then be passed on in `TranscriptCellContent`.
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
/// transcript table refreshes its cells when it does. The action appearing or disappearing (terminal mode, provider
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
/// compared, so the host bumps `revision` whenever `canEdit`, `locked` (or a closure's meaning) changes: the transcript
/// table refreshes its cells (each a hosting root of its own) when it does.
public struct QueueActions: Sendable {
    public var sendNow: @MainActor @Sendable (String) -> Void
    public var cancel: @MainActor @Sendable (String) -> Void
    public var edit: @MainActor @Sendable (String) -> Void
    /// False while the composer holds text: Edit would overwrite the draft, so it shows disabled.
    public var canEdit: Bool
    /// Why nothing can be sent (the composer's own reason): the conversation is open in a terminal (`AgentMode.terminal`:
    /// the daemon refuses Send now, `inTerminal`) or its provider can't run on the host (#235). Send now and Edit show
    /// disabled with that reason; Cancel still works. Nil while sending works.
    public var locked: ComposerDisabledReason?
    public var revision: Int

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
