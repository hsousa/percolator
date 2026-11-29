/// The golden VM images as `xcslot vm image status --json` prints them (ADR 0029): a contract of its own, whatever the
/// store's version; additive fields only.
public enum SlotsVMImages {
    public struct Image: Codable, Equatable, Sendable {
        public var name: String
        public var build: String
        public var sizeBytes: Int64

        public init(name: String, build: String, sizeBytes: Int64) {
            self.name = name
            self.build = build
            self.sizeBytes = sizeBytes
        }
    }

    /// `status --json`: a contract of its own, whatever the store's version. Additive fields only.
    public struct Status: Codable, Equatable, Sendable {
        public var tart: Bool
        public var tartVersion: String?
        public var images: [Image]
        /// Whether this Mac's Xcode build has an image.
        public var current: Bool
        /// This Mac's Xcode build (#1044); nil when it can't be read, or an older `xcslot` answered.
        public var currentBuild: String?

        public init(tart: Bool, tartVersion: String?, images: [Image], current: Bool, currentBuild: String? = nil) {
            self.tart = tart
            self.tartVersion = tartVersion
            self.images = images
            self.current = current
            self.currentBuild = currentBuild
        }

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(tart, forKey: .tart)
            // `null`, never absent.
            try values.encode(tartVersion, forKey: .tartVersion)
            try values.encode(images, forKey: .images)
            try values.encode(current, forKey: .current)
            try values.encode(currentBuild, forKey: .currentBuild)
        }
    }

    /// Whether `text` can be an Xcode build (it becomes part of a VM and a file name).
    public static func isBuild(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// `XCSLOT_VM_RESULTS_KEEP`: result folders kept per checkout.
    public static let defaultResultsKeep = 5

    /// nil = invalid.
    public static func resultsKeep(_ value: String?) -> Int? {
        guard let value, !value.isEmpty else { return defaultResultsKeep }
        return Int(value).flatMap { $0 >= 1 ? $0 : nil }
    }
}
