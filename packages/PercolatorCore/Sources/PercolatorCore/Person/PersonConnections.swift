import Foundation
import OSLog
import PercolatorProtocol

/// Which live local connections are the person (ADR 0005): one whose hello carried a ticket `verifier` redeemed. Set
/// before the welcome goes out, dropped when the connection ends. Remote and `.tool` connections are never marked here
/// (a paired device is the person by pairing). Once `enforce` ran (the daemon has a person rendezvous) it also gates
/// person-only requests (#490); before that every request keeps today's authority.
actor PersonConnections {
    /// What the server does with a request after `admit`.
    enum Admission: Equatable, Sendable {
        case proceed
        case respond(Response)
    }

    private struct Gate {
        var approvals: PersonApprovals
        /// A device is paired (it can be asked, connected or not).
        var paired: @Sendable () async -> Bool
        /// Where an asking connection's process runs (#500) and who last typed there (#491).
        var asker: (@Sendable (UUID) async -> PersonAsker)?
    }

    private let verifier: any PersonVerifier
    private var people: Set<UUID> = []
    private var gate: Gate?

    init(verifier: any PersonVerifier) {
        self.verifier = verifier
    }

    /// Turns the person-only gate on: from now on unverified local clients ask the person through `approvals`. An approval
    /// carries `asker`'s origin and typing provenance for its connection (nil: `PersonOrigin.unknownLocal`, no note).
    func enforce(
        approvals: PersonApprovals, paired: @escaping @Sendable () async -> Bool,
        asker: (@Sendable (UUID) async -> PersonAsker)? = nil
    ) {
        guard gate == nil else { return }
        gate = Gate(approvals: approvals, paired: paired, asker: asker)
    }

    var isEnforcing: Bool { gate != nil }

    /// The nonce a new local connection gets before its hello (#515): a ticket asked for with it redeems only there.
    func open(connection: UUID, peer: PersonPeer?) async -> String {
        await verifier.open(connection: connection, peer: peer)
    }

    /// Redeems `ticket` for `connection` (its hello); true marks it as the person. Nil or a refused ticket leaves it
    /// unverified. Either way the connection's nonce is spent: a ticket only ever rides a hello.
    @discardableResult
    func verify(_ ticket: String?, connection: UUID) async -> Bool {
        guard let ticket else {
            await verifier.close(connection: connection)
            return false
        }
        let redeemed = await verifier.redeem(ticket, connection: connection)
        await verifier.close(connection: connection)
        guard redeemed else {
            Self.logger.notice("refused a person ticket on connection \(connection.uuidString, privacy: .public)")
            return false
        }
        people.insert(connection)
        Self.logger.info("connection \(connection.uuidString, privacy: .public) is the person")
        return true
    }

    /// `log stream --predicate 'subsystem == "dev.percolator.daemon" && category == "person"'` (manual check, #489).
    static let logger = Logger(subsystem: "dev.percolator.daemon", category: "person")

    func isPerson(_ connection: UUID) -> Bool {
        people.contains(connection)
    }

    /// Ends the approvals `connection` asked for (`personDenied` to it); the server calls it before draining the
    /// connection's in-flight requests, which would otherwise wait out each approval.
    func askerGone(_ connection: UUID) async {
        await gate?.approvals.askerGone(connection)
    }

    func forget(_ connection: UUID) async {
        people.remove(connection)
        await verifier.close(connection: connection)
        await gate?.approvals.forgetAsker(connection)
    }

    /// Live person connections, for tests.
    var count: Int { people.count }

    /// Open approvals for a connection that just said hello (never a tool's: the gate's events aren't in its scope).
    func pendingNotices() async -> [Event] {
        guard let gate else { return [] }
        return await gate.approvals.pendingRequests().map { .personApprovalRequested($0) }
    }

    /// The gate (#490) for `request` classified as `kind` (the handler's `personOnly`, asked only while `isEnforcing`).
    /// The person (verified local or paired remote) proceeds, and its `person.approval.answer` is answered here. A tool,
    /// or a non-person's answer: `personRequired`. Else, with nobody to ask (no person connected, nothing paired):
    /// `personRequired`; otherwise the request waits for the person's answer (`personDenied` unless allowed).
    func admit(
        _ request: Request, as kind: PersonOnly?, connection: UUID, isRemote: Bool, isTool: Bool
    ) async -> Admission {
        guard let gate, let kind else { return .proceed }
        if isTool {
            return .respond(.failure(ProtocolError(code: .personRequired, message: "\(request.method) can only come from the person, not an agent's tool")))
        }
        if isRemote || people.contains(connection) {
            guard case .personApprovalAnswer(let params) = request else { return .proceed }
            guard await gate.approvals.answer(id: params.id, allow: params.allow) else {
                return .respond(.failure(ProtocolError(code: .notFound, message: "No such approval")))
            }
            return .respond(.accepted)
        }
        guard case .approvable(let summary) = kind else {
            return .respond(.failure(ProtocolError(code: .personRequired, message: "Only the person can answer this, in Percolator")))
        }
        // No bootstrap window: someone must be there to ask (a person connected now, or a paired device).
        var available = !people.isEmpty
        if !available { available = await gate.paired() }
        guard available else {
            return .respond(.failure(ProtocolError(
                code: .personRequired, message: "\(summary) needs the person's approval: open Percolator or pair a device first"
            )))
        }
        return await ask(gate, summary: summary, connection: connection)
    }

    private func ask(_ gate: Gate, summary: String, connection: UUID) async -> Admission {
        let asker = await gate.asker?(connection) ?? PersonAsker(origin: PersonOrigin.unknownLocal)
        let outcome = await gate.approvals.ask(summary: summary, origin: asker.origin, provenance: asker.provenance, asker: connection)
        Self.logger.notice("person approval for connection \(connection.uuidString, privacy: .public): \(String(describing: outcome), privacy: .public)")
        let message: String
        switch outcome {
        case .allowed: return .proceed
        case .denied: message = "The person denied this: \(summary)"
        case .expired: message = "The person didn't answer in time: \(summary)"
        case .askerGone: message = "The request ended before the person answered"
        case .tooMany: message = "Too many requests are waiting for the person's approval"
        }
        return .respond(.failure(ProtocolError(code: .personDenied, message: message)))
    }
}

/// What an approval says about who asked: `origin` (`PersonOrigin.text`) and the typing provenance note (#491).
struct PersonAsker: Equatable, Sendable {
    var origin: String
    var provenance: String?
}
