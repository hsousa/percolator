import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which pending browser approval a window presents (#321). Pure, so the rules are testable: the oldest request of the
/// session the window is viewing, only when the window may show a sheet now (active, no other sheet, alert or dialog up);
/// one the window already presents stays until it resolves, whatever else comes up (a higher sheet hides it, never
/// replaces it).
enum BrowserApprovalPresentation {
    /// - Parameters:
    ///   - pending: the host's pending requests, oldest first (`DaemonStore.pendingBrowserApprovals`).
    ///   - current: the request id this window presented last.
    ///   - viewing: the session the active window shows (nil: inactive, none selected, or the host's state shown).
    ///   - eligible: nothing else window-modal is up.
    /// - Returns: the id to present, nil for none.
    static func choose(pending: [BrowserApprovalRequest], current: String?, viewing: SessionID?, eligible: Bool) -> String? {
        if let current, pending.contains(where: { $0.id == current }) { return current }
        guard eligible, let viewing else { return nil }
        return pending.first { $0.sessionID == viewing }?.id
    }
}

/// One approval request's sheet: allow (remembered), allow for this session (`.allowOnce`), or deny (remembered) on the host that asked. The
/// buttons arm `armDelay` after the sheet appears, so a Return pressed just as an unsolicited request pops up never
/// answers it. A refused answer stays quiet apart from one line (the request is back in the store's list); `notFound`
/// (answered elsewhere, timed out) needs nothing: the store already dropped the row and the sheet goes with it.
@MainActor @Observable
final class BrowserApprovalSheetModel {
    /// How long after the sheet appears its buttons wait before they work.
    static let armDelay: TimeInterval = 1

    /// Return answers Deny, like the native permission alert's default (the safe answer for an unsolicited prompt).
    static let returnKeyAnswer: BrowserApprovalAnswer = .deny

    let request: BrowserApprovalRequest
    let sessionName: String
    private(set) var isWorking = false
    private(set) var answerFailed = false
    /// When the sheet last appeared (every presentation arms again); nil until it has.
    private(set) var shownAt: Date?

    @ObservationIgnored private let answerAction: @MainActor (String, BrowserApprovalAnswer) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    init(
        request: BrowserApprovalRequest, sessionName: String,
        answer: @escaping @MainActor (String, BrowserApprovalAnswer) async throws -> Void,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.request = request
        self.sessionName = sessionName
        answerAction = answer
        self.now = now
    }

    func markShown(at date: Date? = nil) { shownAt = date ?? now() }

    func isArmed(now: Date) -> Bool {
        guard let shownAt else { return false }
        return now >= shownAt.addingTimeInterval(Self.armDelay)
    }

    func canAct(now: Date) -> Bool { isArmed(now: now) && !isWorking }

    var title: String {
        String(localized: "Allow \(sessionName) to use \(request.site)?")
    }

    /// The first grant of a project adds the account-risk line.
    var showsFirstGrantNote: Bool { request.firstGrant }

    static let consentLine = String(localized: """
        Approval lets the agent read and act on this site. It is consent to act, not a limit on what the agent can see; \
        page content is untrusted.
        """)

    static let firstGrantLine = String(localized: """
        Some sites ban accounts for automated behavior; the agent will act inside your logged-in browser profile.
        """)

    /// Sends `answer` unless the buttons aren't armed yet or one is under way.
    func answer(_ answer: BrowserApprovalAnswer) async {
        guard isArmed(now: now()), !isWorking else { return }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(request.id, answer)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere or timed out: the store dropped it already.
        } catch {
            answerFailed = true
        }
    }
}
