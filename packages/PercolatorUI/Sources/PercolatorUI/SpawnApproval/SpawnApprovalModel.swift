import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One session's pending spawn plan as the person answers it (#1069, ADR 0032): what the agent says it will start (its
/// words, shown as its claim), then Allow (exactly this plan) or Deny. Never expires. Shared by the Mac card (in the
/// asking session's surface) and the iOS row. The buttons work only once the card has been up for `armDelay` (`arm()`),
/// so a click aimed at something else as a card pops up never answers it. `notFound` (answered elsewhere, replaced or
/// revoked) needs nothing: the session's upsert ends the card.
@MainActor @Observable
public final class SpawnApprovalModel {
    /// How long after the card appears its buttons wait before they work.
    public static let armDelay: Duration = .seconds(1)
    /// Items shown before "Show all".
    public static let collapsedItems = 5

    public enum Choice: Sendable { case allow, deny }

    /// One planned session or agent as a row shows it.
    public struct Item: Equatable, Sendable, Identifiable {
        public var id: String
        public var title: String
        /// The agent's purpose; an implicit item's prompt excerpt (`isPrompt`).
        public var text: String
        public var isPrompt: Bool
        /// "agent in this session" (#1454), and non-default choices: "in <project>" (another project, #1132), "project root", provider, model; nil when none.
        public var detail: String?
    }

    nonisolated public let pending: PendingSpawnPlan
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    public private(set) var isArmed = false
    public var isExpanded = false

    @ObservationIgnored private let answerAction: @MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void

    public init(
        pending: PendingSpawnPlan, hostName: String?,
        answer: @escaping @MainActor (PendingSpawnPlan, SpawnApprovalAnswer) async throws -> Void
    ) {
        self.pending = pending
        self.hostName = hostName
        answerAction = answer
    }

    public func arm() { isArmed = true }

    public var canAct: Bool { isArmed && !isWorking && !notThePerson }

    private var count: Int { pending.plan.items.count }

    /// "Start 4 sessions?" / "Start a session?"; "Add 2 agents?" / "Add an agent?" to the asking session (#1454).
    public var title: String {
        switch pending.plan.contents {
        case .sessions: return count == 1 ? String(localized: "Start a session?", bundle: #bundle) : String(localized: "Start \(count) sessions?", bundle: #bundle)
        case .agents: return count == 1 ? String(localized: "Add an agent?", bundle: #bundle) : String(localized: "Add \(count) agents?", bundle: #bundle)
        case .mixed: return String(localized: "Start \(count) sessions and agents?", bundle: #bundle)
        }
    }

    /// What Allow covers, and that agents share the asking session's checkout.
    public var footnote: String {
        switch pending.plan.contents {
        case .sessions:
            return count == 1
                ? String(localized: "Allow starts this session only; anything else the agent wants asks you again.", bundle: #bundle)
                : String(localized: "Allow covers exactly these \(count) sessions; anything else the agent wants asks you again.", bundle: #bundle)
        case .agents:
            return count == 1
                ? String(localized: "It works in this session's checkout. Allow adds this agent only; anything else the agent wants asks you again.", bundle: #bundle)
                : String(localized: "They work in this session's checkout. Allow covers exactly these \(count) agents; anything else the agent wants asks you again.", bundle: #bundle)
        case .mixed:
            return String(localized: "Agents work in this session's checkout. Allow covers exactly these \(count); anything else the agent wants asks you again.", bundle: #bundle)
        }
    }

    /// "New sessions · from “epic”".
    public var eyebrow: String {
        switch pending.plan.contents {
        case .sessions: String(localized: "New sessions · from “\(pending.sessionName)”", bundle: #bundle)
        case .agents: String(localized: "New agents · from “\(pending.sessionName)”", bundle: #bundle)
        case .mixed: String(localized: "New sessions and agents · from “\(pending.sessionName)”", bundle: #bundle)
        }
    }

    /// "“epic” asks", plus "on Studio" for a remote host.
    public var askerLine: String {
        if let hostName { return String(localized: "“\(pending.sessionName)” on \(hostName) asks", bundle: #bundle) }
        return String(localized: "“\(pending.sessionName)” asks", bundle: #bundle)
    }

    /// "As described by the agent: …"; nil when the plan has no summary (only implicit requests).
    public var summaryLine: String? {
        pending.plan.summary.isEmpty ? nil : String(localized: "As described by the agent: \(pending.plan.summary)", bundle: #bundle)
    }

    /// "Parallel" / "One at a time": only for more than one item.
    public var modeLine: String? {
        guard count > 1 else { return nil }
        return pending.plan.mode == .parallel ? String(localized: "In parallel", bundle: #bundle) : String(localized: "One at a time", bundle: #bundle)
    }

    public var items: [Item] {
        pending.plan.items.map { item in
            var details: [String] = []
            if let project = item.projectID {
                details.append(pending.projectNames[project].map { String(localized: "in \($0)", bundle: #bundle) }
                    ?? String(localized: "in another project", bundle: #bundle))
            }
            if item.isAgent { details.append(String(localized: "agent in this session", bundle: #bundle)) }
            if item.workspace == .root { details.append(String(localized: "project root", bundle: #bundle)) }
            if let provider = item.provider { details.append(provider.rawValue) }
            if let model = item.model { details.append(model) }
            let prompt = item.promptExcerpt
            return Item(
                id: item.id, title: item.title, text: prompt ?? item.purpose, isPrompt: prompt != nil,
                detail: details.isEmpty ? nil : details.joined(separator: " · ")
            )
        }
    }

    /// The rows shown: every one when expanded or few, else the first `collapsedItems`.
    public var visibleItems: [Item] { isExpanded ? items : Array(items.prefix(Self.collapsedItems)) }
    /// Rows behind "Show all"; 0 when none.
    public var hiddenCount: Int { isExpanded ? 0 : max(0, count - Self.collapsedItems) }

    /// "Allow 4" / "Allow".
    public var allowTitle: String { count == 1 ? String(localized: "Allow", bundle: #bundle) : String(localized: "Allow \(count)", bundle: #bundle) }

    public static let notThePersonLine = PersonVerification.refusal

    /// Sends the answer unless the card isn't armed yet or one is under way.
    public func answer(_ choice: Choice) async {
        guard canAct else { return }
        let answer: SpawnApprovalAnswer = switch choice {
        case .allow: .allow
        case .deny: .deny
        }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(pending, answer)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere, replaced or revoked: the session's upsert ends the card.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            answerFailed = true
        }
    }
}
