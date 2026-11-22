import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One agent's `session.spawn` request as the person answers it (#699, ADR 0012): Allow once, Allow up to N sessions with
/// M at a time for this session (the numbers editable, starting at the daemon's suggestion), or Deny. Shared by the Mac
/// card (in the asking session's surface) and the iOS row. The buttons work only once the card has been up for
/// `armDelay` (`arm()`), so a click aimed at something else as a request pops up never answers it. `notFound` (answered
/// elsewhere, expired, the agent left) needs nothing: the store dropped the row and the card goes with it.
@MainActor @Observable
public final class SpawnApprovalModel {
    /// How long after the card appears its buttons wait before they work.
    public static let armDelay: Duration = .seconds(1)

    public enum Choice: Sendable { case once, budget, deny }

    nonisolated public let request: SpawnApprovalRequest
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    public private(set) var isArmed = false

    /// Total sessions the budget allows; keeps `1...SpawnBudget.ceiling` and never below `maxConcurrent`'s needs.
    public var max: Int {
        didSet {
            let clamped = Swift.min(Swift.max(max, 1), SpawnBudget.ceiling)
            if clamped != max { max = clamped; return }
            if maxConcurrent > max { maxConcurrent = max }
        }
    }

    /// Sessions running at once; keeps `1...max`.
    public var maxConcurrent: Int {
        didSet {
            let clamped = Swift.min(Swift.max(maxConcurrent, 1), max)
            if clamped != maxConcurrent { maxConcurrent = clamped }
        }
    }

    @ObservationIgnored private let answerAction: @MainActor (String, SpawnApprovalAnswer) async throws -> Void

    public init(
        request: SpawnApprovalRequest, hostName: String?, answer: @escaping @MainActor (String, SpawnApprovalAnswer) async throws -> Void
    ) {
        self.request = request
        self.hostName = hostName
        answerAction = answer
        let total = Swift.min(Swift.max(request.suggestedMax, 1), SpawnBudget.ceiling)
        max = total
        maxConcurrent = Swift.min(Swift.max(request.suggestedMaxConcurrent, 1), total)
    }

    public func arm() { isArmed = true }

    public var canAct: Bool { isArmed && !isWorking && !notThePerson }

    /// "“epic” wants to start a session".
    public var title: String {
        String(localized: "“\(request.sessionName)” wants to start a session", bundle: #bundle)
    }

    /// "On Studio" for a remote host's request; nil for This Mac's.
    public var hostLine: String? { hostName.map { String(localized: "On \($0)", bundle: #bundle) } }

    /// "Allow up to 5, 2 at a time".
    public var budgetLabel: String {
        String(localized: "Allow up to \(max), \(maxConcurrent) at a time", bundle: #bundle)
    }

    public static let notThePersonLine = PersonVerification.refusal

    /// Sends the answer unless the card isn't armed yet or one is under way.
    public func answer(_ choice: Choice) async {
        guard canAct else { return }
        let answer: SpawnApprovalAnswer = switch choice {
        case .once: .allowOnce
        case .budget: .allowBudget(max: max, maxConcurrent: maxConcurrent)
        case .deny: .deny
        }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(request.id, answer)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere, expired or the agent left: the store dropped it already.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            answerFailed = true
        }
    }
}
