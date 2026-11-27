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

    public init(
        tart: Bool? = nil, images: [VMImage]? = nil, currentBuild: String? = nil, setup: VMImageProgress? = nil,
        failure: String? = nil, screenRunAt: Date? = nil
    ) {
        self.tart = tart
        self.images = images
        self.currentBuild = currentBuild
        self.setup = setup
        self.failure = failure
        self.screenRunAt = screenRunAt
    }

    private enum CodingKeys: String, CodingKey {
        case tart, images, currentBuild, setup, failure, screenRunAt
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

    public init(step: String? = nil, percent: Int? = nil) {
        self.step = step
        self.percent = percent
    }

    private enum CodingKeys: String, CodingKey { case step, percent }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        step = (try? container.decodeIfPresent(String.self, forKey: .step)) ?? nil
        percent = ((try? container.decodeIfPresent(Int.self, forKey: .percent)) ?? nil).flatMap { (0...100).contains($0) ? $0 : nil }
    }
}

/// `vmImage.delete`'s params. Added in 150 (#1045).
public struct VMImageDeleteParams: Codable, Hashable, Sendable {
    public var build: String

    public init(build: String) { self.build = build }
}
