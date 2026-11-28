import Foundation

/// `xcslot xcode list --json` (ADR 0031, `kind` `xcodes`): every installed Xcode, newest first. Same `api` rules as
/// `SlotsStatus`: fields only added, decoding lenient (a bad entry is dropped).
public struct SlotsXcodes: Codable, Sendable, Equatable {
    public static let kind = "xcodes"

    public var api: Int
    public var xcodes: [Xcode]

    public init(api: Int = SlotsAPI.current, xcodes: [Xcode]) {
        self.api = api
        self.xcodes = xcodes
    }

    enum CodingKeys: String, CodingKey { case api, kind, xcodes }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        api = try c.decode(Int.self, forKey: .api)
        xcodes = (try? c.decodeIfPresent(Lossy<Xcode>.self, forKey: .xcodes))?.values ?? []
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(api, forKey: .api)
        try c.encode(Self.kind, forKey: .kind)
        try c.encode(xcodes, forKey: .xcodes)
    }

    public struct Xcode: Codable, Sendable, Equatable {
        /// The `.app` bundle, canonical.
        public var path: String
        /// `CFBundleShortVersionString`, e.g. `27.2`.
        public var version: String
        /// `ProductBuildVersion`, e.g. `27B52`.
        public var build: String
        public var beta: Bool
        /// The beta's number when the bundle's name carries it (`Xcode-27.3-beta-2.app`).
        public var betaNumber: Int?
        /// `xcode-select`'s choice.
        public var selected: Bool
        /// This process's `DEVELOPER_DIR`.
        public var active: Bool

        public init(
            path: String, version: String, build: String, beta: Bool = false, betaNumber: Int? = nil,
            selected: Bool = false, active: Bool = false
        ) {
            self.path = path
            self.version = version
            self.build = build
            self.beta = beta
            self.betaNumber = betaNumber
            self.selected = selected
            self.active = active
        }

        /// `<path>/Contents/Developer`: what `DEVELOPER_DIR` names.
        public var developerDir: String { path + "/Contents/Developer" }

        enum CodingKeys: String, CodingKey { case path, version, build, beta, betaNumber, selected, active }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            path = try c.decode(String.self, forKey: .path)
            version = (try? c.decodeIfPresent(String.self, forKey: .version)) ?? ""
            build = (try? c.decodeIfPresent(String.self, forKey: .build)) ?? ""
            beta = (try? c.decodeIfPresent(Bool.self, forKey: .beta)) ?? false
            betaNumber = (try? c.decodeIfPresent(Int.self, forKey: .betaNumber)) ?? nil
            selected = (try? c.decodeIfPresent(Bool.self, forKey: .selected)) ?? false
            active = (try? c.decodeIfPresent(Bool.self, forKey: .active)) ?? false
        }
    }
}
