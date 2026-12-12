import Foundation

// A checkout's slimmed simulator services (ADR 0045, #1322): `simulator.services` -> `simulatorServices`. Added in 185.
// `project.simulatorServices` (the project root's checkout, Settings) and `Service.global|shared`: added in 186 (#1323).

/// `simulator.services`: the session's checkout's services; with `set`/`unset`, first writes `simulators.services` in the
/// checkout's shared `.percolator.json` (`true` keep running, `false` turn off; `unset` = back to the layers below).
/// Session-scoped like every `simulator.*` request.
public struct SimulatorServicesParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var set: [String: Bool]?
    public var unset: [String]?

    public init(sessionID: SessionID, set: [String: Bool]? = nil, unset: [String]? = nil) {
        self.sessionID = sessionID
        self.set = set
        self.unset = unset
    }
}

/// `project.simulatorServices` (#1323): `simulator.services` for the project's root checkout, from Settings (person
/// only, tools denied); `set`/`unset` write `simulators.services` in the project's shared `.percolator.json` (git projects
/// only). Added in 186.
public struct ProjectSimulatorServicesParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var set: [String: Bool]?
    public var unset: [String]?

    public init(projectID: ProjectID, set: [String: Bool]? = nil, unset: [String]? = nil) {
        self.projectID = projectID
        self.set = set
        self.unset = unset
    }
}

/// `simulator.services`' (and `project.simulatorServices`') answer.
public struct SimulatorServicesState: Codable, Hashable, Sendable {
    /// Which layer decided a service's state.
    public enum Source: String, Codable, Hashable, Sendable, CaseIterable {
        /// Built in (or, for a subgroup, its group's state).
        case builtIn
        /// The global `config.json`.
        case global
        /// The checkout's `.percolator.json`.
        case shared
        /// The checkout's `.percolator.local.json`.
        case local
    }

    /// One group or subgroup (`<group>.<name>`), in table order.
    public struct Service: Codable, Hashable, Sendable {
        public var id: String
        public var name: String
        /// What stops working while it is off.
        public var effect: String
        /// Measured saving with the group alone off, MB; nil = unmeasured or within noise.
        public var memoryMB: Int?
        public var running: Bool
        public var source: Source
        /// Its launchd labels the checkout's simulators' runtime has no job for; nil = not checked.
        public var notInRuntime: [String]?
        /// What the global `config.json` sets for exactly this id; nil = unset (or an older daemon). Added in 186 (#1323).
        public var global: Bool?
        /// What the checkout's `.percolator.json` sets for exactly this id; nil = unset (or an older daemon). Added in 186.
        public var shared: Bool?

        public init(
            id: String, name: String, effect: String, memoryMB: Int? = nil, running: Bool, source: Source, notInRuntime: [String]? = nil,
            global: Bool? = nil, shared: Bool? = nil
        ) {
            self.id = id
            self.name = name
            self.effect = effect
            self.memoryMB = memoryMB
            self.running = running
            self.source = source
            self.notInRuntime = notInRuntime
            self.global = global
            self.shared = shared
        }

        private enum CodingKeys: String, CodingKey { case id, name, effect, memoryMB, running, source, notInRuntime, global, shared }

        /// A source a newer daemon names reads as `builtIn`.
        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            name = try container.decode(String.self, forKey: .name)
            effect = try container.decode(String.self, forKey: .effect)
            memoryMB = (try? container.decodeIfPresent(Int.self, forKey: .memoryMB)) ?? nil
            running = try container.decode(Bool.self, forKey: .running)
            source = (try? container.decode(Source.self, forKey: .source)) ?? .builtIn
            notInRuntime = (try? container.decodeIfPresent([String].self, forKey: .notInRuntime)) ?? nil
            global = (try? container.decodeIfPresent(Bool.self, forKey: .global)) ?? nil
            shared = (try? container.decodeIfPresent(Bool.self, forKey: .shared)) ?? nil
        }
    }

    /// A service the checkout's entitlements suggest keeping (`entitlement` found in `file`, relative to the checkout).
    public struct Suggestion: Codable, Hashable, Sendable {
        public var id: String
        public var entitlement: String
        public var file: String

        public init(id: String, entitlement: String, file: String) {
            self.id = id
            self.entitlement = entitlement
            self.file = file
        }
    }

    /// One of the checkout's private simulators.
    public struct Device: Codable, Hashable, Sendable {
        public var udid: String
        public var name: String
        public var booted: Bool
        /// Booted with another set: it reboots as soon as nothing uses it (no lease, hold or stream).
        public var rebootPending: Bool
        /// Booted and changed by this request (#1363): the launchd labels it turned on that started now, without a
        /// reboot; nil = not tried (shut down, unchanged, older daemon or xcslot).
        public var started: [String]?
        /// Booted and changed: the labels it turned on that didn't start now; they start at the device's next boot.
        public var startsAtNextBoot: [String]?

        public init(
            udid: String, name: String, booted: Bool, rebootPending: Bool, started: [String]? = nil, startsAtNextBoot: [String]? = nil
        ) {
            self.udid = udid
            self.name = name
            self.booted = booted
            self.rebootPending = rebootPending
            self.started = started
            self.startsAtNextBoot = startsAtNextBoot
        }

        enum CodingKeys: String, CodingKey { case udid, name, booted, rebootPending, started, startsAtNextBoot }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            udid = try c.decode(String.self, forKey: .udid)
            name = try c.decode(String.self, forKey: .name)
            booted = try c.decode(Bool.self, forKey: .booted)
            rebootPending = try c.decode(Bool.self, forKey: .rebootPending)
            started = Self.labels(c, .started)
            startsAtNextBoot = Self.labels(c, .startsAtNextBoot)
        }

        /// Lossy: a non-list reads nil, non-string entries are dropped.
        private static func labels(_ c: KeyedDecodingContainer<CodingKeys>, _ key: CodingKeys) -> [String]? {
            guard let values = try? c.decodeIfPresent([LossyString].self, forKey: key) else { return nil }
            return values.compactMap(\.value)
        }

        private struct LossyString: Decodable {
            let value: String?
            init(from decoder: any Decoder) throws { value = try? decoder.singleValueContainer().decode(String.self) }
        }
    }

    public var services: [Service]
    public var suggestions: [Suggestion]
    public var devices: [Device]
    /// Ids whose running state this request changed.
    public var changed: [String]
    /// The file this request wrote; nil = nothing written.
    public var written: String?

    public init(services: [Service], suggestions: [Suggestion] = [], devices: [Device] = [], changed: [String] = [], written: String? = nil) {
        self.services = services
        self.suggestions = suggestions
        self.devices = devices
        self.changed = changed
        self.written = written
    }
}
