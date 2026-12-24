import Foundation
import SlotsClient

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
        /// The memory gate's level for this pool when not `.normal` (`MemoryGate.level`, #696); nil otherwise, in
        /// older JSON, or an unknown value.
        public var memory: MemoryPressure?
        /// Waiting tickets' build folders locked by a build outside the queue (folder: pid, `BuildLock`, #1009); nil = none
        /// or older JSON.
        public var outsideHolds: [String: Int32]?
        /// "Cores per build" in force, `xcode` only (#1299); nil elsewhere or in older JSON.
        public var coresPerBuild: SlotsCoresPerBuild?
        /// The running lock tickets that lift some of `waiting` (#1561); nil = none or older JSON.
        public var lenders: [PriorityLender]?

        public init(
            name: String, budget: Int, running: [Ticket], waiting: [Ticket], priority: Priority? = nil, memory: MemoryPressure? = nil,
            outsideHolds: [String: Int32]? = nil, coresPerBuild: SlotsCoresPerBuild? = nil,
            lenders: [PriorityLender]? = nil
        ) {
            self.name = name
            self.budget = budget
            self.running = running
            self.waiting = waiting
            self.priority = priority
            self.memory = memory
            self.outsideHolds = outsideHolds
            self.coresPerBuild = coresPerBuild
            self.lenders = lenders
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            budget = try container.decode(Int.self, forKey: .budget)
            running = try container.decode([Ticket].self, forKey: .running)
            waiting = try container.decode([Ticket].self, forKey: .waiting)
            priority = try container.decodeIfPresent(Priority.self, forKey: .priority)
            memory = try? container.decodeIfPresent(MemoryPressure.self, forKey: .memory)
            outsideHolds = try? container.decodeIfPresent([String: Int32].self, forKey: .outsideHolds)
            coresPerBuild = try? container.decodeIfPresent(SlotsCoresPerBuild.self, forKey: .coresPerBuild)
            lenders = try? container.decodeIfPresent([PriorityLender].self, forKey: .lenders)
        }

        /// The level `ticket` waits on when only the memory gate holds it: `Admission.decide`'s rule (fits, pool not
        /// empty) over `waiting` as ordered (the snapshot ordered it with the run predictions, #752); nil when it runs,
        /// would be admitted, or waits on the budget.
        public func memoryHold(_ ticket: Ticket, now: Date) -> MemoryPressure? {
            guard let memory, memory != .normal, used > 0,
                  let index = waiting.firstIndex(where: { Admission.isSame($0, ticket) }),
                  folderHold(ticket, now: now) == nil, outsideHold(ticket) == nil,
                  Admission.fits(index, line: waiting, free: max(1, budget) - used, idle: false, now: now, held: heldFolders)
            else { return nil }
            return memory
        }

        /// The ticket `ticket` waits on for its build folder (#815): the running one on it, else a waiter ahead that gets
        /// in first (`Admission.decide`'s rule over `waiting` as ordered); nil when it runs or the folder is free.
        public func folderHold(_ ticket: Ticket, now: Date) -> Ticket? {
            guard ticket.admittedAt == nil, let folder = ticket.buildFolder else { return nil }
            if let holder = running.first(where: { $0.buildFolder == folder }) { return holder }
            guard let index = waiting.firstIndex(where: { Admission.isSame($0, ticket) }) else { return nil }
            let walk = Admission.walk(
                index, line: waiting, free: max(1, budget) - used, idle: used == 0, now: now, held: heldFolders
            )
            guard case .folder(_, let ahead) = walk else { return nil }
            return ahead
        }

        /// The pid of the outside build `ticket` waits on (#1009); nil when it runs, a running ticket holds its folder, or
        /// nothing outside does.
        public func outsideHold(_ ticket: Ticket) -> Int32? {
            guard ticket.admittedAt == nil, let folder = ticket.buildFolder, !running.contains(where: { $0.buildFolder == folder })
            else { return nil }
            return outsideHolds?[folder]
        }

        private var heldFolders: Set<String> { Admission.folders(running).union((outsideHolds ?? [:]).keys) }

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
