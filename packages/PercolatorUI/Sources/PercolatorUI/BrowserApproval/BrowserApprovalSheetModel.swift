import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which pending browser approval a window or scene presents (#321, iOS #559). Pure, so the rules are testable: the
/// oldest request of the session the window is viewing, only when the window may show a sheet now (active, no other
/// sheet, alert or dialog up); one the window already presents stays until it resolves, whatever else comes up (a higher
/// sheet hides it, never replaces it).
public enum BrowserApprovalPresentation {
    /// - Parameters:
    ///   - pending: the host's pending requests, oldest first (`DaemonStore.pendingBrowserApprovals`).
    ///   - current: the request id this window presented last.
    ///   - viewing: the session the active window shows (nil: inactive, none selected, or the host's state shown).
    ///   - eligible: nothing else window-modal is up.
    ///   - unverified: the host's daemon doesn't know this app as the person (`DaemonStore.isUnverified`, #561): its
    ///     answer would be refused, so nothing presents (a presented one goes too); the window's banner says why.
    /// - Returns: the id to present, nil for none.
    public static func choose(
        pending: [BrowserApprovalRequest], current: String?, viewing: SessionID?, eligible: Bool, unverified: Bool = false
    ) -> String? {
        guard !unverified else { return nil }
        if let current, pending.contains(where: { $0.id == current }) { return current }
        guard eligible, let viewing else { return nil }
        return pending.first { $0.sessionID == viewing }?.id
    }
}

/// The sheet models of one window or scene: the presented request's model is kept while it is presented (its arming
/// clock survives the body re-running); asking for another request drops the old one.
@MainActor
public final class BrowserApprovalModels {
    private var models: [String: BrowserApprovalSheetModel] = [:]

    public init() {}

    public func model(
        for request: BrowserApprovalRequest, make: () -> BrowserApprovalSheetModel
    ) -> BrowserApprovalSheetModel {
        if let model = models[request.id] { return model }
        let model = make()
        models = [request.id: model]
        return model
    }
}

/// One approval request's sheet: allow (remembered), allow for this session (`.allowOnce`), or deny (remembered) on the
/// host that asked; for a program outside Percolator (#547) only allow for this program (`.allowOnce`) or deny. The
/// buttons arm `armDelay` after the sheet appears, so a Return (or tap) landing just as an unsolicited request pops up
/// never answers it. A refused answer stays quiet apart from one line (the request is back in the store's list);
/// `notFound` (answered elsewhere, timed out) needs nothing: the store already dropped the row and the sheet goes with it.
@MainActor @Observable
public final class BrowserApprovalSheetModel: Identifiable {
    /// How long after the sheet appears its buttons wait before they work.
    public static let armDelay: TimeInterval = 1

    /// Return answers Deny, like the native permission alert's default (the safe answer for an unsolicited prompt).
    public static let returnKeyAnswer: BrowserApprovalAnswer = .deny

    nonisolated public let request: BrowserApprovalRequest
    public let sessionName: String
    /// The asking host's name for a host other than This Mac; nil for This Mac (where the program runs, #547).
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`, #561): the sheet explains and stops answering.
    public private(set) var notThePerson = false
    /// When the sheet last appeared (every presentation arms again); nil until it has.
    public private(set) var shownAt: Date?

    @ObservationIgnored private let answerAction: @MainActor (String, BrowserApprovalAnswer) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    nonisolated public var id: String { request.id }

    public init(
        request: BrowserApprovalRequest, sessionName: String, hostName: String? = nil,
        answer: @escaping @MainActor (String, BrowserApprovalAnswer) async throws -> Void,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.request = request
        self.sessionName = sessionName
        self.hostName = hostName
        answerAction = answer
        self.now = now
    }

    public func markShown(at date: Date? = nil) { shownAt = date ?? now() }

    public func isArmed(now: Date) -> Bool {
        guard let shownAt else { return false }
        return now >= shownAt.addingTimeInterval(Self.armDelay)
    }

    public func canAct(now: Date) -> Bool { isArmed(now: now) && !isWorking && !notThePerson }

    public var title: String {
        guard request.asker != nil else {
            return String(localized: "Allow \(sessionName) to use \(request.site)?", bundle: #bundle)
        }
        return String(localized: "Allow a program that isn't your agent to use \(request.site) in \(sessionName)?", bundle: #bundle)
    }

    /// Where an unverified caller runs (#547, the daemon's words: "from <program> on <tty>, outside Percolator", "from the
    /// shell in <session> ▸ <tab>"); nil for the session's agent.
    public var askerLine: String? {
        request.asker.map { String(localized: "Asked \($0)", bundle: #bundle) }
    }

    /// The remembered Allow is the agent's alone: a program's answers cover its connection only (#547).
    public var offersRememberedAllow: Bool { request.asker == nil }

    public var allowOnceTitle: String {
        request.asker == nil
            ? String(localized: "Allow for this session", bundle: #bundle)
            : String(localized: "Allow for this program", bundle: #bundle)
    }

    public var allowOnceHelp: String {
        request.asker == nil
            ? String(
                localized: "Allowed for this session only, until it is archived or the daemon restarts. Not remembered.",
                bundle: #bundle)
            : String(
                localized: "Allowed for this program until it disconnects. Not remembered, and never for the agent.",
                bundle: #bundle)
    }

    public var consentLine: String { request.asker == nil ? Self.consentLine : Self.programConsentLine(hostName: hostName) }

    /// The first grant of a project adds the account-risk line.
    public var showsFirstGrantNote: Bool { request.firstGrant }

    public static let consentLine = String(localized: """
        Approval lets the agent read and act on this site. It is consent to act, not a limit on what the agent can see; \
        page content is untrusted.
        """, bundle: #bundle)

    /// The program runs on the asking host: "this Mac" for This Mac, else the host by name.
    public static func programConsentLine(hostName: String?) -> String {
        guard let hostName else {
            return String(localized: """
                This is not your agent: a program on this Mac that Percolator can't vouch for wants to read and act on \
                this site in your logged-in browser profile. Allow it only if you started it.
                """, bundle: #bundle)
        }
        return String(localized: """
            This is not your agent: a program on \(hostName) that Percolator can't vouch for wants to read and act on \
            this site in your logged-in browser profile. Allow it only if you started it.
            """, bundle: #bundle)
    }

    public static let firstGrantLine = String(localized: """
        Some sites ban accounts for automated behavior; the agent will act inside your logged-in browser profile.
        """, bundle: #bundle)

    /// Sends `answer` unless the buttons aren't armed yet or one is under way.
    public func answer(_ answer: BrowserApprovalAnswer) async {
        guard canAct(now: now()) else { return }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(request.id, answer)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere or timed out: the store dropped it already.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            answerFailed = true
        }
    }
}
