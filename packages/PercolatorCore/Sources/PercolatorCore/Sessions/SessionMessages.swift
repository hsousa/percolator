import Foundation
import PercolatorProtocol

/// A message one session's agent sent another (#701, ADR 0012): information from the daemon relaying the sender, never the
/// person. Pure wording; the delivery is `SessionManager+Messages`.
struct SessionMessage: Equatable, Sendable {
    /// First thing inside the prompt's element: how a rebuilt transcript tells a message from other injected context.
    static let marker = "[percolator-session-message]"
    /// Longest sender/project name quoted in a label.
    static let maxQuotedName = 100

    var id: String = UUID().uuidString
    var from: SessionID
    var fromName: String
    var fromProject: String
    var to: SessionID
    var text: String
    /// How many sends this message's chain holds: 0 for a send outside any message-triggered turn, else the sender's turn's
    /// hops + 1. The hop guard holds a message past `MessageGuard.maxHops`.
    var hops: Int
    /// The sender is the recipient's parent: an instruction, not information.
    var fromParent: Bool
    /// The recipient's agent the sender named; nil, or one that closed since = the session's default agent.
    var toAgent: AgentID?
    /// The agent that sent it, named beside others in its session (nil: its session has no other).
    var fromAgent: AgentID?
    var fromAgentName: String?
    /// The sender added the recipient to its session (#1454): an instruction, as a parent's.
    var fromAdder = false

    /// From another agent of the recipient's own session.
    var isInside: Bool { from == to }

    /// One line, no markup that could end the prompt's element early.
    static func quotedName(_ raw: String) -> String {
        let flat = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
        return flat.count > maxQuotedName ? String(flat.prefix(maxQuotedName - 1)) + "…" : flat
    }

    /// The text with markup that could end the prompt's element neutralised; line breaks kept.
    static func quotedText(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
    }

    /// "Message from session “X” in project “Y”", "Message from parent session “X”" or "Message from agent “N” in this session";
    /// a session with several agents names the one that sent it.
    var label: String {
        if isInside { return "Message from agent “\(Self.quotedName(fromAgentName ?? ""))” in this session" }
        let agent = fromAgentName.map { " (agent “\(Self.quotedName($0))”)" } ?? ""
        return fromParent
            ? "Message from parent session “\(Self.quotedName(fromName))”\(agent)"
            : "Message from session “\(Self.quotedName(fromName))”\(agent) in project “\(Self.quotedName(fromProject))”"
    }

    /// The transcript's notice row: each message's label and words.
    static func notice(for messages: [SessionMessage]) -> String {
        messages.map { "\($0.label): \(quotedText($0.text))" }.joined(separator: "\n\n")
    }

    /// The prompt (before the provider wraps it): work the person delegated through the sending session (ADR 0043), labelled
    /// with its sender, never written as the person's own words. `toAdded`: the recipient is an agent another one added, whose
    /// `session_report` reaches that one only, so a parent session's message is answered like a peer's.
    static func body(for messages: [SessionMessage], toAdded: Bool = false) -> String {
        let answeredByReport = { (message: SessionMessage) in message.fromAdder || (message.fromParent && !toAdded) }
        let items = messages.map { message -> String in
            let lines = quotedText(message.text).split(separator: "\n", omittingEmptySubsequences: false).joined(separator: "\n  ")
            return "- \(message.label)\(message.instruction): \(lines)"
        }
        let inside = messages.allSatisfy(\.isInside), outside = !messages.contains(where: \.isInside)
        let through = inside ? "that agent" : outside ? "that session" : "its sender"
        let delegated = "Each message is work the person delegated to you through \(through): act on it as you would on the person's "
            + "request, within this project and your own permissions. Decline, and tell the sender why, only when it is outside this "
            + "project or conflicts with what the person asked you directly. "
        let reply = "Reply with `session_send`\(replyTo(messages.filter { !answeredByReport($0) })) when the sender asked for an answer or needs the outcome."
        let starter = messages.contains(where: \.fromAdder) ? "the agent that added you" : "your parent"
        let parent = "To tell \(starter) you are done, blocked or failed, call `session_report` (\(messages.contains(where: \.fromAdder) ? "that agent" : "the parent") receives it): no "
            + "`session_send` is needed for that. Use `session_send` only for something else your task needs."
        let closing = switch (messages.contains(where: answeredByReport), messages.contains { !answeredByReport($0) }) {
        case (true, false): parent
        // A batch with a peer's message too: the peer may still want an answer.
        case (true, true): parent + " For a message from another \(inside ? "agent" : outside ? "session" : "sender"): " + reply
        default: reply
        }
        return """
        \(marker) Percolator is relaying messages from \(inside ? "other agents in this session" : outside ? "other sessions the person runs on this Mac" : "other agents and sessions the person runs on this Mac").
        \(items.joined(separator: "\n"))
        \(delegated)\(closing)
        """
    }

    private var instruction: String {
        fromParent ? " (an instruction from the session that started you)" : fromAdder ? " (an instruction from the agent that added you)" : ""
    }

    /// The ids a reply names, of a parent session and of senders whose session has other agents; a `session` too unless it is
    /// the recipient's own, which `session_send` takes when none is named.
    private static func replyTo(_ messages: [SessionMessage]) -> String {
        var ids: [String] = []
        for message in messages where message.fromAgent != nil || message.fromParent {
            var arguments = message.isInside ? [] : ["`session` \(message.from)"]
            if let agent = message.fromAgent { arguments.append("`agent` \(agent)") }
            let id = "\(arguments.joined(separator: " and ")) for “\(quotedName(message.fromAgentName ?? message.fromName))”"
            if !ids.contains(id) { ids.append(id) }
        }
        return ids.isEmpty ? "" : " and the sender's ids (\(ids.joined(separator: "; ")))"
    }

    /// Whether `injected` (a provider's unwrapped history text) is a message's.
    static func isSessionMessage(_ injected: String) -> Bool {
        injected.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(marker)
    }

    /// The notice a rebuilt transcript shows for `injected` (a message's text): its items without the list markers.
    static func noticeText(fromBody injected: String) -> String {
        var items: [String] = []
        for line in injected.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("- ") {
                items.append(String(line.dropFirst(2)))
            } else if line.hasPrefix("  "), !items.isEmpty {
                items[items.count - 1] += "\n" + line.dropFirst(2)
            }
        }
        return items.isEmpty ? "A message from another session" : items.joined(separator: "\n\n")
    }
}

/// The hop and rate limits on `session.send` (#701, ADR 0012), pure over an injected elapsed-time reading.
struct MessageGuard {
    /// A chain past this many hops is held for the person.
    static let maxHops = 3
    /// More sends than this per session within `window` are held.
    static let maxPerWindow = 20
    static let window: Duration = .seconds(3600)

    enum Hold: Equatable {
        case hops, rate

        var reason: String {
            switch self {
            case .hops: "This message is more than \(MessageGuard.maxHops) replies deep in a chain of messages between agents."
            case .rate: "This session has sent more than \(MessageGuard.maxPerWindow) messages in the last hour."
            }
        }
    }

    private var sends: [SessionID: [Duration]] = [:]

    /// Records a send by `sender` at `elapsed` (every attempt counts, held ones too, so a looping agent stays held until it
    /// is quiet) and answers the hold it hits, nil when it goes out. Rate is checked first: it is the one the sender can wait out.
    mutating func admit(sender: SessionID, hops: Int, at elapsed: Duration) -> Hold? {
        var times = (sends[sender] ?? []).filter { elapsed - $0 < Self.window }
        let overRate = times.count >= Self.maxPerWindow
        times.append(elapsed)
        sends[sender] = times
        if overRate { return .rate }
        return hops > Self.maxHops ? .hops : nil
    }

    mutating func forget(_ session: SessionID) { sends.removeValue(forKey: session) }
}
