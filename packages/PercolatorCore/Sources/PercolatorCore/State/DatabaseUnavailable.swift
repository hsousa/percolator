import PercolatorProtocol

extension ProtocolError {
    /// A change that must be stored, with no database to store it in (a newer daemon's file, an open or read failure).
    static let databaseUnavailable = ProtocolError(
        code: .internalError, message: "Percolator's database is unavailable, so this can't be saved."
    )
}
