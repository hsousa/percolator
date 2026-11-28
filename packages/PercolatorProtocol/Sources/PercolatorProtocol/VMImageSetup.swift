import Foundation

/// The host's UI-test VM images (`xcslot vm image`, ADR 0029) and their setup, for Settings. Added in 150 (#1045).
public struct VMImageState: Codable, Hashable, Sendable {
    /// Whether the host has Tart; nil = not known (no `xcslot`, it didn't answer, or nobody asked yet).
    public var tart: Bool?
    /// The golden images, one per Xcode build; nil = not known.
    public var images: [VMImage]?
    /// The Xcode build of the daemon's environment; nil = not known.
    public var currentBuild: String?
    /// The running `create`; nil when none.
    public var setup: VMImageProgress?
    /// Why the last status read, setup or delete failed; nil when it didn't.
    public var failure: String?
    /// The latest Mac UI run that took this host's screen for lack of Tart or an image.
    public var screenRunAt: Date?
    /// The last setup stopped at the registry pre-check: no image of that Xcode; cleared by the next setup. Added in 153
    /// (#1067).
    public var sourceNeeded: VMImageSourceNeeded?

    public init(
        tart: Bool? = nil, images: [VMImage]? = nil, currentBuild: String? = nil, setup: VMImageProgress? = nil,
        failure: String? = nil, screenRunAt: Date? = nil, sourceNeeded: VMImageSourceNeeded? = nil
    ) {
        self.tart = tart
        self.images = images
        self.currentBuild = currentBuild
        self.setup = setup
        self.failure = failure
        self.screenRunAt = screenRunAt
        self.sourceNeeded = sourceNeeded
    }

    private enum CodingKeys: String, CodingKey {
        case tart, images, currentBuild, setup, failure, screenRunAt, sourceNeeded
    }

    /// Every field optional and tolerant: a wrong type reads as not known, a bad image drops itself only.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tart = (try? container.decodeIfPresent(Bool.self, forKey: .tart)) ?? nil
        images = container.decodeLossyList(VMImage.self, forKey: .images)
        currentBuild = (try? container.decodeIfPresent(String.self, forKey: .currentBuild)) ?? nil
        setup = (try? container.decodeIfPresent(VMImageProgress.self, forKey: .setup)) ?? nil
        failure = (try? container.decodeIfPresent(String.self, forKey: .failure)) ?? nil
        screenRunAt = (try? container.decodeIfPresent(Date.self, forKey: .screenRunAt)) ?? nil
        sourceNeeded = (try? container.decodeIfPresent(VMImageSourceNeeded.self, forKey: .sourceNeeded)) ?? nil
    }
}

/// One golden image. Added in 150 (#1045).
public struct VMImage: Codable, Hashable, Sendable {
    /// The image's Xcode build.
    public var build: String
    public var name: String
    public var sizeBytes: Int64

    public init(build: String, name: String, sizeBytes: Int64) {
        self.build = build
        self.name = name
        self.sizeBytes = sizeBytes
    }
}

/// Where a running setup is. Added in 150 (#1045).
public struct VMImageProgress: Codable, Hashable, Sendable {
    /// The latest step `xcslot` named; nil before the first.
    public var step: String?
    /// The current download's percentage (0...100); nil outside one.
    public var percent: Int?
    /// The Xcode (version or build) the setup was asked for; nil = the active one. Added in 153 (#1067).
    public var xcode: String?

    public init(step: String? = nil, percent: Int? = nil, xcode: String? = nil) {
        self.step = step
        self.percent = percent
        self.xcode = xcode
    }

    private enum CodingKeys: String, CodingKey { case step, percent, xcode }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        step = (try? container.decodeIfPresent(String.self, forKey: .step)) ?? nil
        percent = ((try? container.decodeIfPresent(Int.self, forKey: .percent)) ?? nil).flatMap { (0...100).contains($0) ? $0 : nil }
        xcode = (try? container.decodeIfPresent(String.self, forKey: .xcode)) ?? nil
    }
}

/// `vmImage.delete`'s params. Added in 150 (#1045).
public struct VMImageDeleteParams: Codable, Hashable, Sendable {
    public var build: String

    public init(build: String) { self.build = build }
}

/// `vmImage.setup`'s params (ADR 0031): which installed Xcode, the image to pull instead of the registry's tag, and
/// `update` (also deletes the images of Xcodes no longer installed). All optional: none = create for the active Xcode.
/// Added in 153 (#1067).
public struct VMImageSetupParams: Codable, Hashable, Sendable {
    /// The longest `xcode` or `source` the daemon passes on.
    public static let maxBytes = 256

    /// A version or build (`27.2`, `27C5050`); nil = the active Xcode.
    public var xcode: String?
    /// A Tart image reference (`ghcr.io/…:27.1`); nil = the registry tag of that Xcode, checked first.
    public var source: String?
    /// `vm image update` instead of `create`; false is omitted.
    public var update: Bool

    public init(xcode: String? = nil, source: String? = nil, update: Bool = false) {
        self.xcode = xcode
        self.source = source
        self.update = update
    }

    private enum CodingKeys: String, CodingKey { case xcode, source, update }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        xcode = try container.decodeIfPresent(String.self, forKey: .xcode)
        source = try container.decodeIfPresent(String.self, forKey: .source)
        update = try container.decodeIfPresent(Bool.self, forKey: .update) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(xcode, forKey: .xcode)
        try container.encodeIfPresent(source, forKey: .source)
        if update { try container.encode(update, forKey: .update) }
    }
}

/// A setup the registry pre-check stopped (`xcslot`'s `vmImageSource`): its Xcode has no image there; a retry names a
/// source. Added in 153 (#1067).
public struct VMImageSourceNeeded: Codable, Hashable, Sendable {
    /// The Xcode the setup was asked for (as `VMImageProgress.xcode`); nil = the active one.
    public var xcode: String?
    public var xcodeVersion: String
    public var xcodeBuild: String
    /// The tag this Xcode maps to; nil when none does.
    public var tag: String?
    /// Where the tags live (`ghcr.io/…`): a tag's source is `<repository>:<tag>`.
    public var repository: String
    /// The repository's tags, sorted; empty when they couldn't be read.
    public var tags: [String]

    public init(xcode: String? = nil, xcodeVersion: String, xcodeBuild: String, tag: String? = nil, repository: String, tags: [String]) {
        self.xcode = xcode
        self.xcodeVersion = xcodeVersion
        self.xcodeBuild = xcodeBuild
        self.tag = tag
        self.repository = repository
        self.tags = tags
    }

    /// The source of one of `tags`.
    public func source(tag: String) -> String { "\(repository):\(tag)" }

    private enum CodingKeys: String, CodingKey { case xcode, xcodeVersion, xcodeBuild, tag, repository, tags }

    /// `xcodeBuild` and `repository` required; the rest tolerant, a bad tag drops itself.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        xcode = (try? container.decodeIfPresent(String.self, forKey: .xcode)) ?? nil
        xcodeVersion = (try? container.decodeIfPresent(String.self, forKey: .xcodeVersion)) ?? ""
        xcodeBuild = try container.decode(String.self, forKey: .xcodeBuild)
        tag = (try? container.decodeIfPresent(String.self, forKey: .tag)) ?? nil
        repository = try container.decode(String.self, forKey: .repository)
        tags = container.decodeLossyList(String.self, forKey: .tags) ?? []
    }
}
