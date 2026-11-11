import Foundation
import PercolatorProtocol
import Synchronization

/// Who typed or pasted into a terminal, as the server knows its connection (ADR 0005, #491).
enum Typist: Hashable, Sendable {
    /// A ticket-verified local connection or a paired remote device.
    case person
    /// Anyone else; the label is daemon-worded (never client-chosen text) and ends the provenance note.
    case other(String)

    /// An unverified local client (agent tools can't send terminal input).
    static let unverifiedLocal = Typist.other("a program outside the Percolator app")
}

/// Typing provenance (ADR 0005, #491): per terminal, in memory only, the last connection other than the person that typed
/// into it, when, and whether the person typed there since. A person-only request from that terminal gets
/// ", after typing from <who>" while the input is under `window` old or the person hasn't typed since: an agent typing a
/// command the person runs with Enter within `window` is still noted. The person typing once the input is `window` old
/// drops it (by then they've had the window to see what was typed); a command delayed past the window isn't noted.
final class TerminalTypists: Sendable {
    static let window: Duration = .seconds(30)

    private struct Record {
        var who: String
        var at: Duration
        var personTypedSince = false
    }

    private let records = Mutex<[TerminalID: Record]>([:])
    /// Time since this tracker started, on the injected clock.
    private let elapsed: @Sendable () -> Duration

    init<C: Clock<Duration> & Sendable>(clock: C) {
        let start = clock.now
        elapsed = { start.duration(to: clock.now) }
    }

    convenience init() {
        self.init(clock: ContinuousClock())
    }

    /// Input from `typist` reached the terminal.
    func typed(_ id: TerminalID, by typist: Typist) {
        let now = elapsed()
        records.withLock { records in
            switch typist {
            case .other(let who):
                records[id] = Record(who: who, at: now)
            case .person:
                guard var record = records[id] else { return }
                if now - record.at >= Self.window {
                    records[id] = nil
                } else {
                    record.personTypedSince = true
                    records[id] = record
                }
            }
        }
    }

    /// The note for a person-only request whose origin is `id`, or nil.
    func provenance(for id: TerminalID) -> String? {
        let now = elapsed()
        return records.withLock { records in
            guard let record = records[id] else { return nil }
            guard now - record.at < Self.window || !record.personTypedSince else { return nil }
            return ", after typing from \(record.who)"
        }
    }

    /// The gate's provenance for an asking connection: the note for the terminal `origin` places it in, if any.
    func note(origin: @escaping @Sendable (UUID) async -> TerminalID?) -> @Sendable (UUID) async -> String? {
        { [self] connection in
            guard let terminal = await origin(connection) else { return nil }
            return provenance(for: terminal)
        }
    }

    /// The terminal is gone (closed, archived) or runs a new shell (restarted).
    func forget(_ id: TerminalID) {
        _ = records.withLock { $0.removeValue(forKey: id) }
    }

    /// Terminals with a record, for tests.
    var count: Int { records.withLock { $0.count } }
}
