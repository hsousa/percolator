import Foundation

/// The ONE wording of an intent that failed because the host isn't linked (#989), shared by both apps. Each says what
/// didn't happen. `lost`: the request went out and the link closed before its answer (a failed liveness check, the host
/// removed), so it may have landed after all; otherwise there was no link and nothing went.
public enum NotConnected {
    public enum Intent: Sendable {
        case message, interrupt, queue, answer, task
    }

    public static func text(_ intent: Intent, lost: Bool = false) -> String {
        switch (intent, lost) {
        case (.message, false): "Not connected. Your message wasn't sent."
        case (.message, true): "Lost the connection. Your message may not have been sent."
        case (.interrupt, false): "Not connected. The turn wasn't stopped."
        case (.interrupt, true): "Lost the connection. The turn may not have stopped."
        case (.queue, false): "Not connected. The queued message wasn't changed."
        case (.queue, true): "Lost the connection. The queued message may not have changed."
        case (.answer, false): "Not connected. Your answer wasn't sent."
        case (.answer, true): "Lost the connection. Your answer may not have been sent."
        case (.task, false): "Not connected. The task wasn't stopped."
        case (.task, true): "Lost the connection. The task may not have stopped."
        }
    }
}
