import Foundation
import PercolatorProtocol

/// What a panel's `capabilities` (#1478) let its buttons do, in the person's words: THE wording of each verb for the
/// approval view and Settings > Panels on both apps. A name this client doesn't know shows as written.
public enum PanelCapabilityText {
    /// One shown line: `id` names it for UI tests (`panel-capability-<verb>`, `panel-capability-none`).
    public struct Line: Hashable, Sendable, Identifiable {
        public let id: String
        public let text: String
    }

    /// One line per declared verb, in the manifest's order; a `none` line for an empty list; nil when the daemon sent none
    /// (an older daemon, or a manifest that doesn't load).
    public static func lines(_ capabilities: [String]?) -> [Line]? {
        guard let capabilities else { return nil }
        guard !capabilities.isEmpty else {
            return [Line(id: "panel-capability-none", text: String(localized: "Nothing outside the panel", bundle: #bundle))]
        }
        return capabilities.map { Line(id: "panel-capability-\($0)", text: text(for: $0)) }
    }

    public static var title: String {
        String(localized: "Its buttons can", bundle: #bundle)
    }

    static func text(for verb: String) -> String {
        switch verb {
        case "session.create": String(localized: "Start sessions", bundle: #bundle)
        case "session.open": String(localized: "Open sessions, making a worktree when needed", bundle: #bundle)
        case "open.url": String(localized: "Open web pages", bundle: #bundle)
        case "terminal.run": String(localized: "Run commands in a terminal", bundle: #bundle)
        case "agent.prompt": String(localized: "Send prompts to the session's agent", bundle: #bundle)
        case "composer.insert": String(localized: "Put text or files in the agent's message field", bundle: #bundle)
        default: verb
        }
    }
}
