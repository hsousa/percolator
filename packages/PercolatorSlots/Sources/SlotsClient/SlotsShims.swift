import Foundation

/// `xcslot shims install [<dir>] --json` (`kind` `shims`, ADR 0030): every shim now in `directory`.
public struct SlotsShims: Codable, Sendable, Equatable {
    public static let kind = "shims"

    public var api: Int
    public var directory: String
    public var shims: [Shim]

    public struct Shim: Codable, Sendable, Equatable {
        public static let written = "written"
        public static let unchanged = "unchanged"

        public var tool: String
        public var path: String
        /// Open: `written`, `unchanged`.
        public var change: String

        public init(tool: String, path: String, change: String) {
            self.tool = tool
            self.path = path
            self.change = change
        }

        enum CodingKeys: String, CodingKey { case tool, path, change }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tool = try c.decode(String.self, forKey: .tool)
            path = try c.decode(String.self, forKey: .path)
            change = (try? c.decodeIfPresent(String.self, forKey: .change)) ?? ""
        }
    }

    public init(api: Int = SlotsAPI.current, directory: String, shims: [Shim]) {
        self.api = api
        self.directory = directory
        self.shims = shims
    }

    enum CodingKeys: String, CodingKey { case api, kind, directory, shims }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        directory = (try? c.decodeIfPresent(String.self, forKey: .directory)) ?? ""
        shims = (try? c.decodeIfPresent(Lossy<Shim>.self, forKey: .shims))?.values ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(directory, forKey: .directory)
        try c.encode(shims, forKey: .shims)
    }
}

/// `xcslot shims uninstall [<dir>] --json` (`kind` `shimsRemoved`): the shims deleted (none: an empty list).
public struct SlotsShimsRemoved: Codable, Sendable, Equatable {
    public static let kind = "shimsRemoved"

    public var api: Int
    public var directory: String
    public var removed: [String]

    public init(api: Int = SlotsAPI.current, directory: String, removed: [String]) {
        self.api = api
        self.directory = directory
        self.removed = removed
    }

    enum CodingKeys: String, CodingKey { case api, kind, directory, removed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        directory = (try? c.decodeIfPresent(String.self, forKey: .directory)) ?? ""
        removed = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .removed))?.values ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(directory, forKey: .directory)
        try c.encode(removed, forKey: .removed)
    }
}

/// `xcslot shims status [<dir>] --json` (`kind` `shimsStatus`): whether `directory`'s build tools are xcslot's shims.
public struct SlotsShimsStatus: Codable, Sendable, Equatable {
    public static let kind = "shimsStatus"

    public var api: Int
    public var directory: String
    public var installed: Bool

    public init(api: Int = SlotsAPI.current, directory: String, installed: Bool) {
        self.api = api
        self.directory = directory
        self.installed = installed
    }

    enum CodingKeys: String, CodingKey { case api, kind, directory, installed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        directory = (try? c.decodeIfPresent(String.self, forKey: .directory)) ?? ""
        installed = try c.decode(Bool.self, forKey: .installed)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(directory, forKey: .directory)
        try c.encode(installed, forKey: .installed)
    }
}

/// A `watch --json` line (`kind` `screenRun`): the last Mac UI run that took this screen for lack of Tart or the image.
/// Printed after the first status line when one is on record, then once per new one.
public struct SlotsScreenRun: Codable, Sendable, Equatable {
    public static let kind = "screenRun"

    public var api: Int
    public var at: Date

    public init(api: Int = SlotsAPI.current, at: Date) {
        self.api = api
        self.at = at
    }

    enum CodingKeys: String, CodingKey { case api, kind, at }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        at = try c.decode(Date.self, forKey: .at)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(at, forKey: .at)
    }
}
