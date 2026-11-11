import Foundation
import OSLog

/// Which live local connections are the person (ADR 0005): one whose hello carried a ticket `verifier` redeemed. Set
/// before the welcome goes out, dropped when the connection ends. Remote and `.tool` connections are never marked here
/// (a paired device is the person by pairing).
actor PersonConnections {
    private let verifier: any PersonVerifier
    private var people: Set<UUID> = []

    init(verifier: any PersonVerifier) {
        self.verifier = verifier
    }

    /// Redeems `ticket` for `connection`; true marks it as the person. Nil or a refused ticket leaves it unverified.
    @discardableResult
    func verify(_ ticket: String?, connection: UUID) async -> Bool {
        guard let ticket else { return false }
        guard await verifier.redeem(ticket) else {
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

    func forget(_ connection: UUID) {
        people.remove(connection)
    }

    /// Live person connections, for tests.
    var count: Int { people.count }
}
