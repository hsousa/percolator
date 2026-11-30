internal import GRDB

/// One write transaction (or read snapshot) on the daemon database. Each store's tables add their row methods as
/// `extension DaemonTransaction` in their own file, so writes of several stores that belong together (a session, its
/// prompt queue, its turn log) share one `DaemonDatabase.write`. Valid only inside the closure it was handed to.
///
/// A final class over GRDB's `Database`, never a struct: a struct's stored GRDB field would load GRDB into every
/// importing module (`DaemonDatabase`'s note).
public final class DaemonTransaction {
    let db: Database

    init(_ db: Database) {
        self.db = db
    }

    /// The entity rows (`EntityTable`) in this same transaction.
    public var entities: EntityWriter { EntityWriter(db) }
}

extension DaemonDatabase {
    /// Runs `body` in one write transaction: everything it wrote commits together, or nothing does when it throws.
    /// Synchronous, serialized with every other write: callers run it from their store actor's own queue or `BlockingIO`.
    public func write<T>(_ body: (DaemonTransaction) throws -> T) throws -> T {
        try pool.write { try body(DaemonTransaction($0)) }
    }

    /// Runs `body` on a read snapshot (concurrent with writes). Writing through it throws.
    public func read<T>(_ body: (DaemonTransaction) throws -> T) throws -> T {
        try pool.read { try body(DaemonTransaction($0)) }
    }

    /// Test seam: runs raw SQL (a trigger that makes a table's writes fail, a hostile payload).
    @_spi(Testing) public func execute(sql: String) throws {
        try pool.write { try $0.execute(sql: sql) }
    }
}
