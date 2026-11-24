import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One agent's `session.spawn` request as the person answers it (#699, ADR 0012): Allow (the host's spawn budget, ADR 0023,
/// then covers this session's next children) or Deny. Shared by the Mac
/// card (in the asking session's surface) and the iOS row. The buttons work only once the card has been up for
/// `armDelay` (`arm()`), so a click aimed at something else as a request pops up never answers it. `notFound` (answered
/// elsewhere, expired, the agent left) needs nothing: the store dropped the row and the card goes with it.
@MainActor @Observable
public final class SpawnApprovalModel {
    /// How long after the card appears its buttons wait before they work.
    public static let armDelay: Duration = .seconds(1)

    public enum Choice: Sendable { case allow, deny }

    nonisolated public let request: SpawnApprovalRequest
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    public private(set) var isArmed = false

    @ObservationIgnored private let answerAction: @MainActor (String, SpawnApprovalAnswer) async throws -> Void

    public init(
        request: SpawnApprovalRequest, hostName: String?, answer: @escaping @MainActor (String, SpawnApprovalAnswer) async throws -> Void
    ) {
        self.request = request
        self.hostName = hostName
        answerAction = answer
    }

    public func arm() { isArmed = true }

    public var canAct: Bool { isArmed && !isWorking && !notThePerson }

    /// "“epic” wants to start a session".
    public var title: String {
        String(localized: "“\(request.sessionName)” wants to start a session", bundle: #bundle)
    }

    /// "On Studio" for a remote host's request; nil for This Mac's.
    public var hostLine: String? { hostName.map { String(localized: "On \($0)", bundle: #bundle) } }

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
