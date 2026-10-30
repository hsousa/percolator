#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI

/// Where Copy writes. A value with a closure (not a protocol) so the environment default is `Sendable`; tests record.
public struct MessagePasteboard: Sendable {
    private let write: @MainActor @Sendable (String) -> Void

    public init(write: @escaping @MainActor @Sendable (String) -> Void) { self.write = write }

    @MainActor public func setString(_ string: String) { write(string) }

    #if os(macOS)
    public static let system = named(.general)

    /// Writes plain text to the pasteboard of this name (tests use a private one, never the person's clipboard).
    static func named(_ name: NSPasteboard.Name) -> MessagePasteboard {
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

    public init(pasteboard: MessagePasteboard = .system, reader: MessageReader? = nil) {
        self.pasteboard = pasteboard
        self.reader = reader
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
