import Foundation
import PercolatorClient
import PercolatorProtocol

/// A conversation row to jump to: its absolute index (`Conversation.baseIndex`'s space), who said it and what matched.
public struct TranscriptTarget: Hashable, Sendable {
    public let position: Int
    public let role: HistorySearchRole
    public let terms: [String]

    public init(position: Int, role: HistorySearchRole, terms: [String]) {
        self.position = position
        self.role = role
        self.terms = terms
    }
}

/// What a jump needs of an agent's conversation (`AgentSession`; tests fake it).
@MainActor protocol TranscriptPaging: AnyObject {
    var isLive: Bool { get }
    var conversation: Conversation { get }
    var hasMore: Bool { get }
    var isLoadingOlder: Bool { get }
    func loadOlder(limit: Int?) async -> Bool
}

extension AgentSession: TranscriptPaging {
    var isLive: Bool { phase == .live }
}

enum TranscriptJump {
    enum Outcome: Equatable {
        /// The id of the transcript row holding the target (a tool call's own id, grouped or not).
        case found(String)
        case unreachable
        /// The transcript never got there: no connection, pages that don't land.
        case timedOut
        case cancelled
    }

    /// The largest page the daemon answers (`ConversationWindow`).
    static let pageLimit = 1000
    static let retryDelay = Duration.milliseconds(100)

    /// When a jump gives up. Tests pass a small one: every wait is a main-actor round trip, and a full package run keeps
    /// the main actor busy (#1250).
    struct Budget {
        /// Waits (`retryDelay` each) with no page landing before giving up: another load that never ends, a position
        /// past the conversation's end.
        var maxWaits = 100
        /// Waits for the session to be live (a cold agent, a slow host), counted apart.
        var maxConnectingWaits = 600
        var maxFailedLoads = 3
    }

    /// Pages older items until the target is loaded. A resubscribe replacing the window just pages again.
    @MainActor static func run(
        _ target: TranscriptTarget, in paging: any TranscriptPaging, clock: any Clock<Duration> = ContinuousClock(),
        budget: Budget = Budget()
    ) async -> Outcome {
        var waits = 0, connecting = 0, failures = 0
        while !Task.isCancelled {
            let base = paging.conversation.baseIndex
            if paging.isLive, target.position < base {
                guard paging.hasMore else { return .unreachable }
                if !paging.isLoadingOlder {
                    if await paging.loadOlder(limit: pageLimit) {
                        (waits, failures) = (0, 0)
                        continue
                    }
                    if Task.isCancelled { return .cancelled }
                    // Not a failure when the window changed under the load.
                    if paging.isLive, !paging.isLoadingOlder, paging.conversation.baseIndex == base {
                        failures += 1
                        if failures >= budget.maxFailedLoads { return .timedOut }
                    }
                }
            } else if paging.isLive, target.position - base < paging.conversation.items.count {
                return rowID(for: target, in: paging.conversation).map(Outcome.found) ?? .unreachable
            }
            if paging.isLive { waits += 1 } else { connecting += 1 }
            guard waits <= budget.maxWaits, connecting <= budget.maxConnectingWaits else { return .timedOut }
            do { try await clock.sleep(for: retryDelay) } catch { return .cancelled }
        }
        return .cancelled
    }

    /// The row of the target's item: a prompt's own, else the reply block or tool call holding most of the terms (the
    /// first when none does). nil: not loaded, or an item the search doesn't index.
    static func rowID(for target: TranscriptTarget, in conversation: Conversation) -> String? {
        let offset = target.position - conversation.baseIndex
        guard conversation.items.indices.contains(offset) else { return nil }
        switch conversation.items[offset] {
        case .user(let message):
            return message.parentToolUseID == nil && !message.isInterruptMarker ? message.id : nil
        case .assistant(let message):
            guard message.parentToolUseID == nil else { return nil }
            var best: (id: String, found: Int)?
            for (index, block) in message.blocks.enumerated() {
                let id: String, text: String
                switch block {
                case .text(let reply) where target.role != .tool: (id, text) = ("\(message.id)#\(index)", reply)
                // A todo call has no row (the task card).
                case .toolUse(let use) where target.role != .assistant && !TodoState.toolNames.contains(use.name):
                    (id, text) = (use.id, ([use.name] + strings(in: use.input)).joined(separator: "\n"))
                default: continue
                }
                let found = target.terms.count { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
                if found > best?.found ?? -1 { best = (id, found) }
            }
            return best?.id
        default:
            return nil
        }
    }

    private static func strings(in value: JSONValue) -> [String] {
        switch value {
        case .string(let string): [string]
        case .array(let values): values.flatMap(strings(in:))
        case .object(let fields): fields.values.flatMap(strings(in:))
        default: []
        }
    }
}

/// A row the transcript should scroll to and highlight, once: the host that does marks it done.
@MainActor final class TranscriptReveal {
    let rowID: String
    var isDone = false

    init(rowID: String) { self.rowID = rowID }
}
