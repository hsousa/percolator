import Foundation

/// `xcslot sim list --json` (`kind` `sims`, ADR 0030): the simulator registry of this store, each entry with what
/// `simctl` and the device lease say of it.
public struct SlotsSimList: Codable, Sendable, Equatable {
    public static let kind = "sims"

    public var api: Int
    public var sims: [Sim]
    /// False when `simctl list` failed: every `state` and `directory` is then nil and nothing is `expired`.
    public var listed: Bool

    public init(api: Int = SlotsAPI.current, sims: [Sim], listed: Bool) {
        self.api = api
        self.sims = sims
        self.listed = listed
    }

    enum CodingKeys: String, CodingKey { case api, kind, sims, listed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        sims = (try? c.decodeIfPresent(Lossy<Sim>.self, forKey: .sims))?.values ?? []
        listed = (try? c.decodeIfPresent(Bool.self, forKey: .listed)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(sims, forKey: .sims)
        try c.encode(listed, forKey: .listed)
    }

    /// One registered simulator.
    public struct Sim: Codable, Sendable, Equatable {
        public var udid: String
        /// The checkout it was made for (canonical path).
        public var worktree: String
        public var registeredAt: Date
        /// nil from `sim register` and older writers.
        public var name: String?
        public var lastUsed: Date?
        /// A run on it failed with its runtime not installed (#1030).
        public var runtimeMissing: Bool?
        /// `simctl`'s state (`Booted`, `Shutdown`, …); nil = not listed (deleted behind the registry's back) or no list.
        public var state: String?
        /// Its device folder (`…/Devices/<udid>`), when listed.
        public var directory: String?
        /// An xcslot run holds its device lease; nil = couldn't tell (callers treat it as held).
        public var leased: Bool?
        /// Tells one lease from the next while `leased` (#1612); opaque. nil = not leased, its claim couldn't be read, or
        /// an older xcslot.
        public var leaseID: String?
        /// The run that holds it still waits for its pool slot, so nothing runs on the device; nil = it runs, or unknown.
        public var leaseQueued: Bool?
        /// Its worktree is gone (`--gone`'s rule: not a directory, not on an unmounted volume, unreadable = present).
        public var gone: Bool
        /// Private (name starts with the `--prefix`), shut down or unlisted, untouched past the retention.
        public var expired: Bool
        /// Private: the off ids of its slimmed services (`SlotsSimServices`, ADR 0045); nil = not private (never
        /// slimmed) or an older xcslot.
        public var servicesOff: [String]?

        public init(
            udid: String, worktree: String, registeredAt: Date, name: String? = nil, lastUsed: Date? = nil,
            runtimeMissing: Bool? = nil, state: String? = nil, directory: String? = nil, leased: Bool? = nil, gone: Bool = false,
            expired: Bool = false, servicesOff: [String]? = nil, leaseID: String? = nil, leaseQueued: Bool? = nil
        ) {
            self.udid = udid
            self.worktree = worktree
            self.registeredAt = registeredAt
            self.name = name
            self.lastUsed = lastUsed
            self.runtimeMissing = runtimeMissing
            self.state = state
            self.directory = directory
            self.leased = leased
            self.gone = gone
            self.expired = expired
            self.servicesOff = servicesOff
            self.leaseID = leaseID
            self.leaseQueued = leaseQueued
        }

        enum CodingKeys: String, CodingKey {
            case udid, worktree, registeredAt, name, lastUsed, runtimeMissing, state, directory, leased, gone, expired, servicesOff, leaseID,
                 leaseQueued
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            udid = try c.decode(String.self, forKey: .udid)
            worktree = (try? c.decodeIfPresent(String.self, forKey: .worktree)) ?? ""
            registeredAt = (try? c.decodeIfPresent(Date.self, forKey: .registeredAt)) ?? Date(timeIntervalSince1970: 0)
            name = try? c.decodeIfPresent(String.self, forKey: .name)
            lastUsed = try? c.decodeIfPresent(Date.self, forKey: .lastUsed)
            runtimeMissing = try? c.decodeIfPresent(Bool.self, forKey: .runtimeMissing)
            state = try? c.decodeIfPresent(String.self, forKey: .state)
            directory = try? c.decodeIfPresent(String.self, forKey: .directory)
            leased = try? c.decodeIfPresent(Bool.self, forKey: .leased)
            gone = (try? c.decodeIfPresent(Bool.self, forKey: .gone)) ?? false
            expired = (try? c.decodeIfPresent(Bool.self, forKey: .expired)) ?? false
            servicesOff = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .servicesOff))?.values
            leaseID = try? c.decodeIfPresent(String.self, forKey: .leaseID)
            leaseQueued = try? c.decodeIfPresent(Bool.self, forKey: .leaseQueued)
        }
    }
}

/// `xcslot sim ensure --json` (`kind` `sim`): the simulator found or created, registered to the worktree.
public struct SlotsSimEnsured: Codable, Sendable, Equatable {
    public static let kind = "sim"

    public var api: Int
    public var udid: String
    public var name: String
    public var created: Bool

    public init(api: Int = SlotsAPI.current, udid: String, name: String, created: Bool) {
        self.api = api
        self.udid = udid
        self.name = name
        self.created = created
    }

    enum CodingKeys: String, CodingKey { case api, kind, udid, name, created }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        udid = try c.decode(String.self, forKey: .udid)
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        created = (try? c.decodeIfPresent(Bool.self, forKey: .created)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(udid, forKey: .udid)
        try c.encode(name, forKey: .name)
        try c.encode(created, forKey: .created)
    }
}

/// `xcslot sim delete|expire --json` (`kind` `simChanges`): what each simulator it was asked about became.
public struct SlotsSimChanges: Codable, Sendable, Equatable {
    public static let kind = "simChanges"

    public var api: Int
    /// Deleted (or already gone: "Invalid device") and dropped from the registry.
    public var deleted: [String]
    /// `expire --shutdown`: shut down.
    public var shutDown: [String]
    /// `expire`: booted private simulators whose use was recorded (`lastUsed`).
    public var touched: [String]
    /// Left alone: its name's ensure lock was held, it was leased or in use again, or no longer expired/booted.
    public var skipped: [String]
    /// `simctl` failed; the registry entry stays.
    public var failed: [Failure]

    public init(
        api: Int = SlotsAPI.current, deleted: [String] = [], shutDown: [String] = [], touched: [String] = [],
        skipped: [String] = [], failed: [Failure] = []
    ) {
        self.api = api
        self.deleted = deleted
        self.shutDown = shutDown
        self.touched = touched
        self.skipped = skipped
        self.failed = failed
    }

    public struct Failure: Codable, Sendable, Equatable {
        public var udid: String
        public var message: String

        public init(udid: String, message: String) {
            self.udid = udid
            self.message = message
        }

        enum CodingKeys: String, CodingKey { case udid, message }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            udid = try c.decode(String.self, forKey: .udid)
            message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        }
    }

    enum CodingKeys: String, CodingKey { case api, kind, deleted, shutDown, touched, skipped, failed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        func strings(_ key: CodingKeys) -> [String] { (try? c.decodeIfPresent(Lossy<String>.self, forKey: key))?.values ?? [] }
        deleted = strings(.deleted)
        shutDown = strings(.shutDown)
        touched = strings(.touched)
        skipped = strings(.skipped)
        failed = (try? c.decodeIfPresent(Lossy<Failure>.self, forKey: .failed))?.values ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(shutDown, forKey: .shutDown)
        try c.encode(touched, forKey: .touched)
        try c.encode(skipped, forKey: .skipped)
        try c.encode(failed, forKey: .failed)
    }
}

/// `xcslot sim import --json` (`kind` `simImport`): how many entries another store's registry added to this one.
public struct SlotsSimImported: Codable, Sendable, Equatable {
    public static let kind = "simImport"

    public var api: Int
    public var added: Int

    public init(api: Int = SlotsAPI.current, added: Int) {
        self.api = api
        self.added = added
    }

    enum CodingKeys: String, CodingKey { case api, kind, added }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        added = (try? c.decodeIfPresent(Int.self, forKey: .added)) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(added, forKey: .added)
    }
}

/// A `sim … --json` command that failed (`kind` `error`), printed instead of its document; exit 1, or 75 for `gaveUp`.
public struct SlotsSimError: Codable, Sendable, Equatable, Error {
    public static let kind = "error"

    /// Open: a newer xcslot may add codes.
    public struct Code: RawRepresentable, Codable, Sendable, Hashable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// The simulator of that name is registered to another live worktree (`udid`, `owner`).
        public static let ownedElsewhere = Code(rawValue: "ownedElsewhere")
        /// Another `sim ensure` of the name kept its lock past the wait.
        public static let gaveUp = Code(rawValue: "gaveUp")
        /// The registry can't be read or written.
        public static let registry = Code(rawValue: "registry")
        /// Anything else (`simctl` failed, unknown type, missing worktree).
        public static let failed = Code(rawValue: "failed")

        public init(from decoder: any Decoder) throws { rawValue = try decoder.singleValueContainer().decode(String.self) }
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(rawValue)
        }
    }

    public var api: Int
    public var code: Code
    public var message: String
    public var udid: String?
    public var owner: String?

    public init(api: Int = SlotsAPI.current, code: Code, message: String, udid: String? = nil, owner: String? = nil) {
        self.api = api
        self.code = code
        self.message = message
        self.udid = udid
        self.owner = owner
    }

    enum CodingKeys: String, CodingKey { case api, kind, code, message, udid, owner }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        code = (try? c.decodeIfPresent(Code.self, forKey: .code)) ?? .failed
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        udid = try? c.decodeIfPresent(String.self, forKey: .udid)
        owner = try? c.decodeIfPresent(String.self, forKey: .owner)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
        try c.encodeIfPresent(udid, forKey: .udid)
        try c.encodeIfPresent(owner, forKey: .owner)
    }
}

/// One `sim … --json` document read back: the expected kind, an error document, or neither.
public enum SlotsSimReply<Document: Decodable & Sendable & Equatable>: Sendable, Equatable {
    case value(Document)
    case error(SlotsSimError)
    /// A version this client didn't ask for.
    case unsupported(api: Int)
    /// Not one JSON object with an integer `api` and the expected `kind` (or `error`).
    case malformed

    private struct Header: Decodable {
        var api: Int
        var kind: String?
    }

    /// `output` = the command's whole stdout (one document, trailing newline allowed).
    public static func decode(_ output: Data, kind: String, api: Int = SlotsAPI.current) -> SlotsSimReply {
        let decoder = SlotsAPI.decoder()
        guard let header = try? decoder.decode(Header.self, from: output) else { return .malformed }
        guard header.api == api else { return .unsupported(api: header.api) }
        switch header.kind {
        case kind?: return (try? decoder.decode(Document.self, from: output)).map(SlotsSimReply.value) ?? .malformed
        case SlotsSimError.kind?: return (try? decoder.decode(SlotsSimError.self, from: output)).map(SlotsSimReply.error) ?? .malformed
        default: return .malformed
        }
    }
}
