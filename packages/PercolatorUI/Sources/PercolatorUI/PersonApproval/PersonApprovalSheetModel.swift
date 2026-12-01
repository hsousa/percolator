import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Which pending person approval (#492, ADR 0005) a window presents. Pure: the oldest request of the host the window
/// shows, only while the window is the active one and may show a sheet now (no other sheet, alert or dialog up); one the
/// window already presents stays until it resolves, whatever else comes up. Other windows and hosts rely on the
/// notification (`PersonApprovalNotices`).
public enum PersonApprovalPresentation {
    /// - Parameters:
    ///   - pending: the shown host's pending requests, oldest first (`DaemonStore.pendingPersonApprovals`); pass none
    ///     while the host isn't connected (the list is stale until the next Welcome's replay).
    ///   - current: the request id this window presented last.
    ///   - active: the window is the key window of the active app.
    ///   - eligible: nothing else window-modal is up.
    ///   - elsewhere: the requests other windows present: never a second sheet for one request.
    ///   - unverified: the host's daemon doesn't know this app as the person (`DaemonStore.isUnverified`, #561): it can't
    ///     answer, so nothing presents (a presented one goes too); the window's banner says why.
    /// - Returns: the id to present, nil for none.
    public static func choose(
        pending: [PersonApprovalRequest], current: String?, active: Bool, eligible: Bool, elsewhere: Set<String> = [],
        unverified: Bool = false
    ) -> String? {
        guard !unverified else { return nil }
        if let current, pending.contains(where: { $0.id == current }) { return current }
        guard active, eligible else { return nil }
        return pending.first { !elsewhere.contains($0.id) }?.id
    }
}

/// One person approval's sheet: Allow once or Deny (never "always": ADR 0005) on the host that asked. The buttons arm
/// `armDelay` after each appearance, so a Return pressed just as an unsolicited request pops up never answers it.
/// `notFound` (answered elsewhere, expired, asker gone) needs nothing: the store dropped the row and the sheet goes with
/// it; any other failure shows one line (the row is back in the store's list).
@MainActor @Observable
public final class PersonApprovalSheetModel: Identifiable {
    /// How long after the sheet appears its buttons wait before they work.
    public static let armDelay: TimeInterval = 1

    /// Return answers Deny: the safe answer for an unsolicited prompt.
    public static let returnKeyAllows = false

    nonisolated public let request: PersonApprovalRequest
    /// The request's: iOS presents it by `.sheet(item:)` (#1141).
    nonisolated public var id: String { request.id }
    /// The asking host's name for a remote host; nil for This Mac.
    public let hostName: String?
    public private(set) var isWorking = false
    public private(set) var answerFailed = false
    /// The daemon refused the answer as not the person's (`personRequired`, #561): the sheet explains and stops answering.
    public private(set) var notThePerson = false
    /// When the sheet last appeared (every presentation arms again); nil until it has.
    public private(set) var shownAt: Date?

    @ObservationIgnored private let answerAction: @MainActor (String, Bool) async throws -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(
        request: PersonApprovalRequest, hostName: String?,
        answer: @escaping @MainActor (String, Bool) async throws -> Void,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.request = request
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

    public static let notThePersonLine = PersonVerification.refusal

    /// "Pair a new device with this Mac?" (the daemon words the summary).
    public var title: String { String(localized: "\(request.summary)?", bundle: #bundle) }

    /// "Asked from the shell in main ▸ zsh, after typing from …." Display only: never a trust input.
    public var originLine: String {
        String(localized: "Asked \(request.origin)\(request.provenance ?? "").", bundle: #bundle)
    }

    /// "On Studio" for a remote host's request; nil for This Mac's.
    public var hostLine: String? { hostName.map { String(localized: "On \($0)", bundle: #bundle) } }

    public static let warningLine = String(
        localized: "Something other than you is asking for this. Allow it only if you started it just now.", bundle: #bundle)

    /// Sends the answer unless the buttons aren't armed yet or one is under way.
    public func answer(allow: Bool) async {
        guard canAct(now: now()) else { return }
        isWorking = true
        answerFailed = false
        defer { isWorking = false }
        do {
            try await answerAction(request.id, allow)
        } catch let error as ProtocolError where error.code == .notFound {
            // Answered elsewhere, expired or the asker left: the store dropped it already.
        } catch let error as ProtocolError where error.code == .personRequired {
            notThePerson = true
        } catch {
            answerFailed = true
        }
    }
}
