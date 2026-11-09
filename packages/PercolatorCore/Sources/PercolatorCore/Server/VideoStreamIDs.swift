import Foundation
import PercolatorProtocol
import Synchronization

/// Video stream ids per connection (#317): one counter shared by simulator lanes and browser media, so ids never
/// collide; `owner` routes a data frame. Ids = `SimulatorWire.streamFlag` | 1...0x3FFF_FFFF, wrap skipping live ids.
final class VideoStreamIDs: Sendable {
    enum Owner: Equatable, Sendable { case simulator, browser }

    static let maxCounter: UInt32 = 0x3FFF_FFFF

    private struct PerConnection: Sendable {
        var counter: UInt32 = 0
        var owned: [UInt32: Owner] = [:]
    }

    private let state = Mutex<[UUID: PerConnection]>([:])

    init() {}

    func allocate(connection: UUID, owner: Owner) -> UInt32 {
        state.withLock { all in
            var entry = all[connection] ?? PerConnection()
            var id: UInt32
            repeat {
                entry.counter = entry.counter >= Self.maxCounter ? 1 : entry.counter + 1
                id = SimulatorWire.streamFlag | entry.counter
            } while entry.owned[id] != nil
            entry.owned[id] = owner
            all[connection] = entry
            return id
        }
    }

    func release(connection: UUID, id: UInt32) {
        state.withLock { all in
            all[connection]?.owned[id] = nil
            // The counter stays (ids keep moving forward until the connection ends).
        }
    }

    func owner(connection: UUID, id: UInt32) -> Owner? {
        state.withLock { $0[connection]?.owned[id] }
    }

    /// Called once both owners ran their own `connectionEnded`.
    func connectionEnded(_ connection: UUID) {
        _ = state.withLock { $0.removeValue(forKey: connection) }
    }

    /// Test seam: the next allocation for `connection` uses `value + 1` (wrap tests).
    func setCounter(_ value: UInt32, connection: UUID) {
        state.withLock { all in
            var entry = all[connection] ?? PerConnection()
            entry.counter = value
            all[connection] = entry
        }
    }
}
