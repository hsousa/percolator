import Foundation

/// `xcslot derived-data delete --json` (`kind` `derivedDataChanges`, #1221): the DerivedData folders it deleted. It prints no
/// `error` document: a refusal (unsupported `--api`, a usage error) leaves stdout empty (exit 64), which `SlotsSimReply`
/// reads as malformed.
public struct SlotsDerivedDataChanges: Codable, Sendable, Equatable {
    public static let kind = "derivedDataChanges"

    public var api: Int
    /// Deleted folders (absolute paths).
    public var deleted: [String]
    /// Folders that couldn't be deleted; their registry entries stay.
    public var failed: [Failure]

    public init(api: Int = SlotsAPI.current, deleted: [String] = [], failed: [Failure] = []) {
        self.api = api
        self.deleted = deleted
        self.failed = failed
    }

    public struct Failure: Codable, Sendable, Equatable {
        public var folder: String
        public var message: String

        public init(folder: String, message: String) {
            self.folder = folder
            self.message = message
        }

        enum CodingKeys: String, CodingKey { case folder, message }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            folder = try c.decode(String.self, forKey: .folder)
            message = (try? c.decodeIfPresent(String.self, forKey: .message)) ?? ""
        }
    }

    enum CodingKeys: String, CodingKey { case api, kind, deleted, failed }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        deleted = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .deleted))?.values ?? []
        failed = (try? c.decodeIfPresent(Lossy<Failure>.self, forKey: .failed))?.values ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(failed, forKey: .failed)
    }
}
