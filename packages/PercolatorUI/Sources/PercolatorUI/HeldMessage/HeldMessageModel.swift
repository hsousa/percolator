import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// A message between sessions the hop guard holds for the person (#701, ADR 0012): Release delivers it to the recipient,
/// Drop discards it. Shared by the Mac card (in the sending session's surface) and the iOS row. The buttons work only once
/// the card has been up for `armDelay` (`arm()`), so a click aimed at something else as it pops up never answers it.
/// `notFound` (answered elsewhere, a session was archived) needs nothing: the store dropped the row and the card goes with it.
@MainActor @Observable
public final class HeldMessageModel {
    /// How long after the card appears its buttons wait before they work.
    public static let armDelay: Duration = .seconds(1)

    nonisolated public let message: HeldSessionMessage
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    public private(set) var isArmed = false

    @ObservationIgnored private let answerAction: @MainActor (String, Bool) async throws -> Void

    public init(message: HeldSessionMessage, hostName: String?, answer: @escaping @MainActor (String, Bool) async throws -> Void) {
        self.message = message
        self.hostName = hostName
        answerAction = answer
    }

    public func arm() { isArmed = true }

    public var canAct: Bool { isArmed && !isWorking && !notThePerson }

    /// "“epic” wants to message “fix-a”".
    public var title: String {
        String(localized: "“\(message.fromName)” wants to message “\(message.toName)”", bundle: #bundle)
    }

    /// "On Studio" for a remote host's message; nil for This Mac's.
    public var hostLine: String? { hostName.map { String(localized: "On \($0)", bundle: #bundle) } }

    public static let notThePersonLine = PersonVerification.refusal

    /// Sends the answer unless the card isn't armed yet or one is under way.
    public func answer(release: Bool) async {
        guard canAct else { return }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(message.id, release)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere or a session went away: the store dropped it already.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            answerFailed = true
        }
    }
}
