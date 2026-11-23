import Foundation
import PercolatorProtocol

/// What happened to a child session that its parent hears about (#700, ADR 0012). Pure wording; the delivery is
/// `SessionManager+ChildEvents`.
struct ChildEvent: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case reported(SessionOutcomeState, String)
        case needsYou(tool: String?, detail: String?)
        case crashed(String?)
        case detached
    }

    /// First thing inside the prompt's element: how a rebuilt transcript tells a child event from other injected context.
    static let marker = "[percolator-child-event]"
    /// Longest words quoted from a child (names, summaries, requests, exit messages).
    static let maxQuoted = 200

    var child: SessionID?
    var childName: String
    var kind: Kind

    init(child: SessionID? = nil, childName: String, kind: Kind) {
        self.child = child
        self.childName = childName
        self.kind = kind
    }

    /// One line, no markup that could end the prompt's element early, cut to `maxQuoted`.
    static func quoted(_ raw: String) -> String {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > maxQuoted ? String(flat.prefix(maxQuoted - 1)) + "…" : flat
    }

    var line: String {
        let name = "Child “\(Self.quoted(childName))”"
        switch kind {
        case let .reported(state, summary): return "\(name) reported \(state.rawValue): \(Self.quoted(summary))"
        case let .needsYou(tool, detail):
            let what = [tool, detail].compactMap { $0 }.map(Self.quoted).filter { !$0.isEmpty }.joined(separator: ": ")
            return what.isEmpty ? "\(name) needs you" : "\(name) needs you: \(what)"
        case let .crashed(message):
            let why = message.map(Self.quoted) ?? ""
            return why.isEmpty ? "\(name) crashed" : "\(name) crashed: \(why)"
        case .detached: return "\(name) was detached by you"
        }
    }

    /// The transcript's notice row: the events' lines.
    static func notice(for events: [ChildEvent]) -> String { events.map(\.line).joined(separator: "\n") }

    /// The prompt (before the provider wraps it): framed as information from the daemon, never the person.
    static func body(for events: [ChildEvent]) -> String {
        """
        \(marker) Percolator is telling you about the child sessions you started. This is information from the daemon, not a message from the person.
        \(events.map { "- \($0.line)" }.joined(separator: "\n"))
        A child's needs-you request waits for the person: you can't answer it. Carry on with your task.
        """
    }

    /// Whether `injected` (a provider's unwrapped history text) is a child event's.
    static func isChildEvent(_ injected: String) -> Bool {
        injected.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(marker)
    }

    /// The notice a rebuilt transcript shows for `injected` (a child event's text): its bullet lines.
    static func noticeText(fromBody injected: String) -> String {
        let lines = injected.split(separator: "\n").filter { $0.hasPrefix("- ") }.map { String($0.dropFirst(2)) }
        return lines.isEmpty ? "A child session event" : lines.joined(separator: "\n")
    }
}

/// What an agent's own status told the daemon about its session, for its parent (#700).
enum ChildSignal: Sendable {
    case needsYou(PendingRequestSummary)
    case crashed(AgentExit)
}
