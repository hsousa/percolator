import Foundation

/// `xcslot vm image create|update --json` when the registry has no image of the chosen Xcode (ADR 0031, `kind`
/// `vmImageSource`): printed before any download, exit 1. Same `api` rules as `SlotsStatus`.
public struct SlotsVMImageSource: Codable, Sendable, Equatable {
    public static let kind = "vmImageSource"

    public var api: Int
    public var xcodeVersion: String
    public var xcodeBuild: String
    public var beta: Bool
    public var betaNumber: Int?
    /// The tag this Xcode maps to; nil when none does (a beta without its number, an unreadable version).
    public var tag: String?
    public var repository: String
    /// The repository's tags, sorted; empty when they could not be read.
    public var tags: [String]
    /// What to pass instead (`--source <ref>`).
    public var hint: String

    public init(
        api: Int = SlotsAPI.current, xcodeVersion: String, xcodeBuild: String, beta: Bool = false, betaNumber: Int? = nil,
        tag: String?, repository: String, tags: [String], hint: String
    ) {
        self.api = api
        self.xcodeVersion = xcodeVersion
        self.xcodeBuild = xcodeBuild
        self.beta = beta
        self.betaNumber = betaNumber
        self.tag = tag
        self.repository = repository
        self.tags = tags
        self.hint = hint
    }

    enum CodingKeys: String, CodingKey { case api, kind, xcodeVersion, xcodeBuild, beta, betaNumber, tag, repository, tags, hint }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        xcodeVersion = (try? c.decodeIfPresent(String.self, forKey: .xcodeVersion)) ?? ""
        xcodeBuild = (try? c.decodeIfPresent(String.self, forKey: .xcodeBuild)) ?? ""
        beta = (try? c.decodeIfPresent(Bool.self, forKey: .beta)) ?? false
        betaNumber = (try? c.decodeIfPresent(Int.self, forKey: .betaNumber)) ?? nil
        tag = (try? c.decodeIfPresent(String.self, forKey: .tag)) ?? nil
        repository = (try? c.decodeIfPresent(String.self, forKey: .repository)) ?? ""
        tags = (try? c.decodeIfPresent(Lossy<String>.self, forKey: .tags))?.values ?? []
        hint = (try? c.decodeIfPresent(String.self, forKey: .hint)) ?? ""
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(xcodeVersion, forKey: .xcodeVersion)
        try c.encode(xcodeBuild, forKey: .xcodeBuild)
        try c.encode(beta, forKey: .beta)
        try c.encodeIfPresent(betaNumber, forKey: .betaNumber)
        // `null`, never absent.
        try c.encode(tag, forKey: .tag)
        try c.encode(repository, forKey: .repository)
        try c.encode(tags, forKey: .tags)
        try c.encode(hint, forKey: .hint)
    }
}
