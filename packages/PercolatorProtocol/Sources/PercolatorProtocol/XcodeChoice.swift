import Foundation

/// The Xcode a project or session launches with (ADR 0031, #1066). Added in 151.
public enum XcodeChoice {
    /// The longest choice the daemon stores.
    public static let maxBytes = 64
}

/// `project.setXcode`'s params: a version or build (`27.2`, `27C5050`); nil clears. Added in 151 (#1066).
public struct ProjectXcodeParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var xcode: String?

    public init(projectID: ProjectID, xcode: String?) {
        self.projectID = projectID
        self.xcode = xcode
    }
}

/// `project.setUITestsScreen`'s params: true = the project's UI tests may take this Mac's screen without a VM, false = never,
/// nil clears (the default). Added in 154 (#1011).
public struct ProjectUITestsScreenParams: Codable, Hashable, Sendable {
    public var projectID: ProjectID
    public var allowed: Bool?

    public init(projectID: ProjectID, allowed: Bool?) {
        self.projectID = projectID
        self.allowed = allowed
    }
}

/// `session.setXcode`'s params: a version or build over the project's; nil clears (the project's applies). Added in 151 (#1066).
public struct SessionXcodeParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var xcode: String?

    public init(sessionID: SessionID, xcode: String?) {
        self.sessionID = sessionID
        self.xcode = xcode
    }
}

/// `xcode.list`'s answer: the host's installed Xcodes, newest first, as `xcslot xcode list` read them. Added in 151 (#1066).
public struct XcodeList: Codable, Hashable, Sendable {
    public var xcodes: [XcodeInstall]

    public init(xcodes: [XcodeInstall]) { self.xcodes = xcodes }

    private enum CodingKeys: String, CodingKey { case xcodes }

    /// A bad entry drops itself only.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        xcodes = container.decodeLossyList(XcodeInstall.self, forKey: .xcodes) ?? []
    }
}

/// One installed Xcode. Added in 151 (#1066).
public struct XcodeInstall: Codable, Hashable, Sendable {
    /// The `.app` bundle.
    public var path: String
    /// `27.2`.
    public var version: String
    /// `27C5050`.
    public var build: String
    public var beta: Bool
    /// The beta's number when the bundle's name carries it; nil otherwise.
    public var betaNumber: Int?
    /// `xcode-select`'s choice: what a launch with no choice uses.
    public var selected: Bool

    public init(path: String, version: String, build: String, beta: Bool = false, betaNumber: Int? = nil, selected: Bool = false) {
        self.path = path
        self.version = version
        self.build = build
        self.beta = beta
        self.betaNumber = betaNumber
        self.selected = selected
    }

    private enum CodingKeys: String, CodingKey { case path, version, build, beta, betaNumber, selected }

    /// `path`, `version` and `build` required; the rest tolerant (wrong type = false / nil).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        version = try container.decode(String.self, forKey: .version)
        build = try container.decode(String.self, forKey: .build)
        beta = (try? container.decodeIfPresent(Bool.self, forKey: .beta)) ?? false
        betaNumber = (try? container.decodeIfPresent(Int.self, forKey: .betaNumber)) ?? nil
        selected = (try? container.decodeIfPresent(Bool.self, forKey: .selected)) ?? false
    }
}
