import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// The first submission's question as the person answers it (#1592, ADR 0061): where the project's work would land and the
/// command that must pass, which they may change unless the project's settings name it. Shared by both apps. The buttons work
/// only once the card has been up for `armDelay`. It answers for exactly the request it shows: one that changed meanwhile
/// (`notFound`) can't be approved here, its successor comes as another card.
@MainActor @Observable
public final class MergeQueueConsentModel {
    public static let armDelay: Duration = .seconds(1)

    public enum Choice: Sendable { case allow, landWithoutChecks, notNow }

    nonisolated public let pending: PendingMergeConsent
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    /// The command as the person left it, kept outside the card (`MergeConsentDrafts`).
    public var verify: String {
        get { drafts[pending.id].verify ?? pending.request.verify ?? "" }
        set { drafts[pending.id].verify = newValue }
    }
    /// The project hasn't said how its work lands: the card asks that first (ADR 0065).
    public var asksMethod: Bool { request.asksMethod == true }
    /// The way chosen on the card; the queue where it doesn't ask.
    public var method: LandingMethod {
        get { asksMethod ? drafts[pending.id].method : .queue }
        set { drafts[pending.id].method = newValue }
    }
    /// For everyone who works on the project, not only the person.
    public var shares: Bool {
        get { asksMethod && drafts[pending.id].shares }
        set { drafts[pending.id].shares = newValue }
    }
    public private(set) var isArmed = false
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// Why the daemon couldn't take the answer, in its words.
    public private(set) var refusal: String?
    /// The daemon refused the answer as not the person's (`personRequired`).
    public private(set) var notThePerson = false
    /// The request changed or was answered elsewhere.
    public private(set) var isOutdated = false

    @ObservationIgnored private let drafts: MergeConsentDrafts
    @ObservationIgnored private let answerAction: @MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void

    public init(
        pending: PendingMergeConsent, hostName: String? = nil, drafts: MergeConsentDrafts,
        answer: @escaping @MainActor (PendingMergeConsent, MergeConsentAnswer) async throws -> Void
    ) {
        self.pending = pending
        self.hostName = hostName
        self.drafts = drafts
        answerAction = answer
    }

    public func arm() { isArmed = true }

    private var request: MergeQueueConsentRequest { pending.request }

    public var canAct: Bool { isArmed && !isWorking && !notThePerson && !isOutdated }
    /// The command is the project settings': shown, not edited, and landing without it isn't offered.
    public var canEdit: Bool { !request.isConfigured }
    /// What the queue would do is shown, and approved, only with the queue.
    public var usesQueue: Bool { method == .queue }
    public var offersWithoutChecks: Bool { usesQueue && canEdit }
    /// Without a command the person must say so (Land Without Checks).
    public var canAllow: Bool { canAct && (!usesQueue || !verify.allSatisfy(\.isWhitespace)) }

    public var eyebrow: String {
        let name = asksMethod ? String(localized: "Landing", bundle: #bundle) : String(localized: "Merge queue", bundle: #bundle)
        return hostName.map { "\(name) · \($0)" } ?? name
    }

    public var title: String {
        if asksMethod { return String(localized: "How should work land in \(pending.projectName)?", bundle: #bundle) }
        return request.replaces == nil
            ? String(localized: "Let Percolator land work in \(pending.projectName)?", bundle: #bundle)
            : String(localized: "Change how Percolator lands work in \(pending.projectName)?", bundle: #bundle)
    }

    public var explanation: String {
        asksMethod
            ? String(localized: "Agents in this project follow your choice. You can change it in the project’s settings.", bundle: #bundle)
            : String(localized: "Work that sessions submit is checked, then pushed without asking again.", bundle: #bundle)
    }

    /// Under each way to land.
    nonisolated public static func detail(_ method: LandingMethod) -> String {
        switch method {
        case .queue: String(localized: "Percolator checks it, then pushes it without asking again.", bundle: #bundle)
        case .pullRequest: String(localized: "The agent opens one and gives you the link.", bundle: #bundle)
        case .leave: String(localized: "The agent stops at a finished branch.", bundle: #bundle)
        }
    }

    public var sharesNote: String {
        shares
            ? String(localized: "The agent also commits the choice to .percolator.json with its work.", bundle: #bundle)
            : String(localized: "Kept in your .percolator.local.json.", bundle: #bundle)
    }

    /// "main on origin", with the remote's address apart.
    public var target: String { MergeQueueWords.target(request.destination) }
    public var targetURL: String { request.destination.url }

    /// In a session that waits behind the one asking: what the answer is about. True whether both ask for the same or not.
    public var scope: String? {
        guard pending.isBehindAnother else { return nil }
        return String(localized: "Another session asked first. Your answer covers every session that asks for the same.", bundle: #bundle)
    }

    /// What the approval in force has where this asks for something else; nil: the same, or nothing approved yet.
    public var previousTarget: String? {
        guard let old = request.replaces?.destination, old != request.destination else { return nil }
        return before("\(MergeQueueWords.target(old)) (\(old.url))")
    }

    public var previousVerify: String? {
        guard let old = request.replaces, old.verify != request.verify else { return nil }
        return before(old.verify ?? String(localized: "no checks", bundle: #bundle))
    }

    public var previousLanded: String? {
        guard let old = request.replaces, old.landed != request.landed else { return nil }
        return before(old.landed ?? String(localized: "nothing", bundle: #bundle))
    }

    private func before(_ value: String) -> String { String(localized: "Before: \(value)", bundle: #bundle) }

    /// What the branch runs after each landing: approved with the rest, never edited here.
    public var landed: String? { request.landed }
    /// A command approved before that no longer runs: said, though there is nothing to run.
    public var dropsLanded: Bool { landed == nil && previousLanded != nil }

    public var landedNote: String {
        String(localized: "From \(request.destination.branch)'s shared settings. Runs outside the agent's sandbox.", bundle: #bundle)
    }

    public var commandNote: String {
        canEdit
            ? String(localized: "Runs outside the agent's sandbox.", bundle: #bundle)
            : String(localized: "From this project's settings. Runs outside the agent's sandbox.", bundle: #bundle)
    }

    public var notice: String? {
        if notThePerson { return PersonVerification.refusal }
        if isOutdated { return String(localized: "This request changed or was answered already.", bundle: #bundle) }
        if let refusal { return refusal }
        if answerFailed { return String(localized: "Couldn't send your answer. Try again.", bundle: #bundle) }
        return nil
    }

    private func allow(verify: String?) -> MergeConsentAnswer {
        asksMethod ? .allow(verify: usesQueue ? verify : nil, method: method, shares: shares) : .allow(verify: verify)
    }

    public func answer(_ choice: Choice) async {
        let answer: MergeConsentAnswer
        switch choice {
        case .allow:
            guard canAllow else { return }
            // A settings command goes back as it was shown.
            answer = allow(verify: canEdit ? verify : request.verify)
        case .landWithoutChecks:
            guard canAct, offersWithoutChecks else { return }
            answer = allow(verify: nil)
        case .notNow:
            guard canAct else { return }
            answer = .decline
        }
        isWorking = true
        answerFailed = false
        refusal = nil
        defer { isWorking = false }
        do {
            try await answerAction(pending, answer)
        } catch let error as ProtocolError where error.code == .notFound {
            isOutdated = true
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch let error as ProtocolError where error.code == .invalidRequest || error.code == .configFileInvalid {
            refusal = error.message
        } catch {
            answerFailed = true
        }
    }
}
