import Foundation

/// `<pool>:<seq>`: a queued or running job, as `cancel` takes it.
public enum SlotsJobID {
    public static func parse(_ id: String) -> (pool: String, seq: UInt64)? {
        guard let colon = id.lastIndex(of: ":") else { return nil }
        let pool = String(id[..<colon])
        let digits = id[id.index(after: colon)...]
        guard !pool.isEmpty, !digits.isEmpty, digits.utf8.allSatisfy({ (0x30...0x39).contains($0) }), let seq = UInt64(digits) else { return nil }
        return (pool, seq)
    }
}

/// `xcslot prioritize <worktree> --json` (`kind` `prioritized`, ADR 0030): the priority written to every pool.
public struct SlotsPrioritized: Codable, Sendable, Equatable {
    public static let kind = "prioritized"

    public var api: Int
    public var worktree: String
    public var until: Date
    /// Worktrees inside `worktree` left out; nil = none.
    public var exclude: [String]?

    public init(api: Int = SlotsAPI.current, worktree: String, until: Date, exclude: [String]? = nil) {
        self.api = api
        self.worktree = worktree
        self.until = until
        self.exclude = exclude
    }

    enum CodingKeys: String, CodingKey { case api, kind, worktree, until, exclude }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        worktree = try c.decode(String.self, forKey: .worktree)
        until = try c.decode(Date.self, forKey: .until)
        exclude = (try? c.decodeIfPresent([String].self, forKey: .exclude)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(worktree, forKey: .worktree)
        try c.encode(until, forKey: .until)
        try c.encodeIfPresent(exclude, forKey: .exclude)
    }
}

/// `xcslot cancel <pool>:<seq> --json` (`kind` `cancelled`): the job's run got SIGTERM.
public struct SlotsCancelled: Codable, Sendable, Equatable {
    public static let kind = "cancelled"

    public var api: Int
    public var id: String

    public init(api: Int = SlotsAPI.current, id: String) {
        self.api = api
        self.id = id
    }

    enum CodingKeys: String, CodingKey { case api, kind, id }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        id = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(id, forKey: .id)
    }
}

/// `xcslot budget <pool> <n> --json` (`kind` `budget`): the pool's budget written to the store's `config.json`.
public struct SlotsBudgetSet: Codable, Sendable, Equatable {
    public static let kind = "budget"

    public var api: Int
    public var pool: String
    public var budget: Int

    public init(api: Int = SlotsAPI.current, pool: String, budget: Int) {
        self.api = api
        self.pool = pool
        self.budget = budget
    }

    enum CodingKeys: String, CodingKey { case api, kind, pool, budget }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        pool = (try? c.decodeIfPresent(String.self, forKey: .pool)) ?? ""
        budget = (try? c.decodeIfPresent(Int.self, forKey: .budget)) ?? 0
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(pool, forKey: .pool)
        try c.encode(budget, forKey: .budget)
    }
}

/// `xcslot cores <value> --json` (`kind` `cores`): "cores per build" written to the store's `config.json` (#1299).
public struct SlotsCoresSet: Codable, Sendable, Equatable {
    public static let kind = "cores"

    public var api: Int
    /// `SlotsCoresPerBuild.text`.
    public var value: String

    public init(api: Int = SlotsAPI.current, value: String) {
        self.api = api
        self.value = value
    }

    enum CodingKeys: String, CodingKey { case api, kind, value }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        value = (try? c.decodeIfPresent(String.self, forKey: .value)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(value, forKey: .value)
    }
}

/// A `prioritize`, `cancel`, `budget`, `cores`, `follow` or `shims` that failed (`kind` `error`), printed instead of its document; exit 1.
public struct SlotsQueueError: Codable, Sendable, Equatable, Error {
    public static let kind = "error"

    /// Open: a newer xcslot may add codes.
    public struct Code: RawRepresentable, Codable, Sendable, Hashable {
        public var rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }
        /// No live job of that id (finished, released, or its process is gone); `follow`: no timeline for it.
        public static let notFound = Code(rawValue: "notFound")
        /// `budget`: `config.json` can't be edited (unparseable, wrong shape, too large); it is untouched.
        public static let invalidConfig = Code(rawValue: "invalidConfig")
        /// `shims install`: a tool path holds a file that isn't an xcslot shim; nothing was written.
        public static let foreignFile = Code(rawValue: "foreignFile")
        /// Anything else (the store can't be read or written, the signal was refused).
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

    public init(api: Int = SlotsAPI.current, code: Code, message: String) {
        self.api = api
        self.code = code
        self.message = message
    }

    enum CodingKeys: String, CodingKey { case api, kind, code, message }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        code = (try? c.decodeIfPresent(Code.self, forKey: .code)) ?? .failed
        message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(code, forKey: .code)
        try c.encode(message, forKey: .message)
    }
}

/// One `prioritize`/`cancel`/`budget` document read back: the expected kind, an error document, or neither.
public enum SlotsQueueReply<Document: Decodable & Sendable & Equatable>: Sendable, Equatable {
    case value(Document)
    case error(SlotsQueueError)
    /// A version this client didn't ask for.
    case unsupported(api: Int)
    /// Not one JSON object with an integer `api` and the expected `kind` (or `error`).
    case malformed

    private struct Header: Decodable {
        var api: Int
        var kind: String?
    }

    /// `output` = the command's whole stdout (one document, trailing newline allowed).
    public static func decode(_ output: Data, kind: String, api: Int = SlotsAPI.current) -> SlotsQueueReply {
        let decoder = SlotsAPI.decoder()
        guard let header = try? decoder.decode(Header.self, from: output) else { return .malformed }
        guard header.api == api else { return .unsupported(api: header.api) }
        switch header.kind {
        case kind?: return (try? decoder.decode(Document.self, from: output)).map(SlotsQueueReply.value) ?? .malformed
        case SlotsQueueError.kind?:
            return (try? decoder.decode(SlotsQueueError.self, from: output)).map(SlotsQueueReply.error) ?? .malformed
        default: return .malformed
        }
    }
}
