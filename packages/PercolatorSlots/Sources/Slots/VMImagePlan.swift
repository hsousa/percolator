import Foundation

/// Pure decisions of `xcslot vm image` (ADR 0029): the golden images, one per Xcode build, shared by every project; the
/// I/O is `Sources/xcslot/VMImage*.swift`.
public enum VMImagePlan {
    public enum Command: Equatable, Sendable {
        case create(Options), update(Options), status(json: Bool), delete(build: String?)
        /// Hidden: the part of `create`/`update` that holds the VM seat.
        case stage([String])
    }

    public struct Options: Equatable, Sendable {
        /// `--source`; nil = Cirrus Labs' image of this Mac's Xcode version.
        public var source: String?
        public var cpu: Int
        public var memory: Int

        public init(source: String? = nil, cpu: Int = 4, memory: Int = 8192) {
            self.source = source
            self.cpu = cpu
            self.memory = memory
        }
    }

    /// A row of `tart list --format json`.
    public struct Entry: Equatable, Sendable, Decodable {
        public var source: String
        public var name: String
        public var sizeGB: Int

        public init(source: String, name: String, sizeGB: Int) {
            self.source = source
            self.name = name
            self.sizeGB = sizeGB
        }

        private enum CodingKeys: String, CodingKey {
            case source = "Source", name = "Name", size = "Size"
        }

        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            source = try values.decode(String.self, forKey: .source)
            name = try values.decode(String.self, forKey: .name)
            sizeGB = (try? values.decode(Int.self, forKey: .size)) ?? 0
        }
    }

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

    public static let temporarySuffix = ".tmp"
    /// `<store>/vm-screen-run`: rewritten when a Mac UI run takes this screen because Tart or the image is missing; the
    /// daemon reads its modification time (#1045). Like `status --json`, a contract: never moved.
    public static let screenRunMarker = "vm-screen-run"
    public static let sourceRepository = "ghcr.io/cirruslabs/macos-golden-gate-xcode"
    /// About 60 GB pulled plus the 85 GB image.
    public static let requiredBytes: Int64 = 150_000_000_000
    public static let installHint = "tart not found (XCSLOT_TART or PATH): install it with `brew install openai/tools/tart`"

    /// The `Xcode X.Y` line of `xcodebuild -version`'s output.
    public static func xcodeVersion(versionOutput: String) -> String? {
        let prefix = "Xcode "
        guard let line = versionOutput.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix(prefix) }) else { return nil }
        let version = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        return !version.isEmpty && version.allSatisfy { $0.isASCII && ($0.isNumber || $0 == ".") } ? version : nil
    }

    public static func sourceRef(xcodeVersion: String) -> String { "\(sourceRepository):\(xcodeVersion)" }
    public static func name(build: String) -> String { VMPlan.imagePrefix + build }
    public static func temporaryName(build: String) -> String { name(build: build) + temporarySuffix }

    /// Whether `text` can be an Xcode build (it becomes part of a VM and a file name).
    public static func isBuild(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    /// The Xcode build of a finished golden image's name, else nil.
    public static func build(ofImage name: String) -> String? {
        guard name.hasPrefix(VMPlan.imagePrefix) else { return nil }
        let build = String(name.dropFirst(VMPlan.imagePrefix.count))
        return isBuild(build) ? build : nil
    }

    public static func parse(tartList: Data) -> [Entry]? { try? JSONDecoder().decode([Entry].self, from: tartList) }

    /// The finished golden images, by name.
    public static func images(_ entries: [Entry]) -> [Image] {
        entries.compactMap { entry in
            guard entry.source == "local", let build = build(ofImage: entry.name) else { return nil }
            return Image(name: entry.name, build: build, sizeBytes: Int64(entry.sizeGB) * 1_000_000_000)
        }.sorted { $0.name < $1.name }
    }

    /// The image whose lock guards `name`: a temporary clone belongs to the image it becomes.
    public static func lockedImage(of name: String) -> String {
        name.hasSuffix(temporarySuffix) ? String(name.dropLast(temporarySuffix.count)) : name
    }

    /// Of the local VMs, what `update` deletes (golden images and temporary clones other than the current image) and what it
    /// spares because it is in use (`inUse` = locked image names).
    public static func updatePlan(names: [String], currentBuild: String, inUse: Set<String>) -> (delete: [String], inUse: [String]) {
        let current = name(build: currentBuild)
        let superseded = names.filter { $0 != current && build(ofImage: lockedImage(of: $0)) != nil }.sorted()
        return (
            superseded.filter { !inUse.contains(lockedImage(of: $0)) }, superseded.filter { inUse.contains(lockedImage(of: $0)) }
        )
    }

    /// The pulled copies to delete once cloned: the ref, and its repository's digest rows this pull added (other tags of the
    /// repository keep theirs).
    public static func pulledRows(ref: String, before: [Entry], after: [Entry]) -> [String] {
        let repository: Substring
        if let at = ref.firstIndex(of: "@") {
            repository = ref[..<at]
        } else if let colon = ref.lastIndex(of: ":"), !ref[colon...].contains("/") {
            repository = ref[..<colon]
        } else {
            repository = ref[...]
        }
        let known = Set(before.map(\.name))
        let pulled = after.filter { $0.source != "local" }.map(\.name)
        return pulled.filter { $0 == ref } + pulled.filter { $0 != ref && $0.hasPrefix("\(repository)@sha256:") && !known.contains($0) }
    }

    /// Why `free` bytes are too few, else nil.
    public static func spaceShortfall(free: Int64) -> String? {
        guard free < requiredBytes else { return nil }
        return "needs about \(requiredBytes / 1_000_000_000) GB free, only \(max(0, free) / 1_000_000_000) GB available"
    }
}
