import Foundation

/// The live store: every pool with a directory, ordered by `PoolRank`.
public struct StoreSnapshot: Codable, Sendable, Equatable {
    public struct Pool: Codable, Sendable, Equatable {
        public var name: String
        public var budget: Int
        /// Admitted tickets, oldest admission first.
        public var running: [Ticket]
        /// Unadmitted tickets in admission order (`Admission.order`).
        public var waiting: [Ticket]
        public var priority: Priority?

        public init(name: String, budget: Int, running: [Ticket], waiting: [Ticket], priority: Priority? = nil) {
            self.name = name
            self.budget = budget
            self.running = running
            self.waiting = waiting
            self.priority = priority
        }

        /// Sum of the running tickets' weights.
        public var used: Int { running.reduce(0) { $0 + $1.weight } }
    }

    public var pools: [Pool]
    /// Held or awaited device leases (#487); absent in older JSON.
    public var devices: [DeviceStatus]

    public init(pools: [Pool], devices: [DeviceStatus] = []) {
        self.pools = pools
        self.devices = devices
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pools = try container.decode([Pool].self, forKey: .pools)
        devices = try container.decodeIfPresent([DeviceStatus].self, forKey: .devices) ?? []
    }
}
