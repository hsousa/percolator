import Foundation
import SlotsClient

/// Pure decisions of `xcslot vm image` (ADR 0029): the golden images, one per Xcode build, shared by every project; the
/// I/O is `Sources/xcslot/VMImage*.swift`.
public enum VMImagePlan {
    public enum Command: Equatable, Sendable {
        case create(Options), update(Options), status(json: Bool, xcode: String? = nil), delete(build: String?)
        /// Hidden: the part of `create`/`update` that holds the VM seat.
        case stage([String])
    }

    public struct Options: Equatable, Sendable {
        /// `--source`; nil = Cirrus Labs' image of this Mac's Xcode version.
        public var source: String?
        public var cpu: Int
        public var memory: Int
        /// `--xcode <version|build|path>`; nil = the active Xcode.
        public var xcode: String?
        /// `--json [--api N]`: a failed source check prints `SlotsVMImageSource`.
        public var json: Bool
        public var api: Int?

        public init(
            source: String? = nil, cpu: Int = 4, memory: Int = 8192, xcode: String? = nil, json: Bool = false, api: Int? = nil
        ) {
            self.source = source
            self.cpu = cpu
            self.memory = memory
            self.xcode = xcode
            self.json = json
            self.api = api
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

    public enum SourceCheck: Equatable, Sendable {
        case found(String)
        case missing(SlotsVMImageSource)
    }

    public static func sourceRef(tag: String) -> String { "\(sourceRepository):\(tag)" }
    /// The Cirrus tag of `xcode` (ADR 0031): a release is its version without trailing zeros (`27.0` -> `27`), a beta
    /// `<that>-beta-<n>` (`27-beta-6`, `27.3-beta-2`); nil for a beta without its number or an unreadable version.
    public static func tag(for xcode: InstalledXcode) -> String? {
        let parts = xcode.version.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let version = XcodeOrder.trimmed(parts.compactMap { Int($0) }).map(String.init).joined(separator: ".")
        guard xcode.beta else { return version }
        return xcode.betaNumber.map { "\(version)-beta-\($0)" }
    }

    /// Whether the registry has an image of `xcode` (`tags` nil = unreadable: trust the mapped tag, the pull will tell).
    public static func checkSource(xcode: InstalledXcode, tags: [String]?) -> SourceCheck {
        let tag = tag(for: xcode)
        if let tag, tags?.contains(tag) ?? true { return .found(sourceRef(tag: tag)) }
        return .missing(SlotsVMImageSource(
            xcodeVersion: xcode.version, xcodeBuild: xcode.build, beta: xcode.beta, betaNumber: xcode.betaNumber, tag: tag,
            repository: sourceRepository, tags: (tags ?? []).sorted(),
            hint: "pass --source <ref> (an image of Xcode \(xcode.build)), e.g. \(sourceRepository):<tag>"
        ))
    }

    /// The registry's `GET /v2/<repo>/tags/list` body.
    public static func parse(tagList: Data) -> [String]? {
        struct List: Decodable { var tags: [String]? }
        return (try? JSONDecoder().decode(List.self, from: tagList)).map { $0.tags ?? [] }
    }

    /// The registry's anonymous token answer.
    public static func parse(tokenResponse: Data) -> String? {
        struct Token: Decodable { var token: String? }
        return (try? JSONDecoder().decode(Token.self, from: tokenResponse))?.token.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static let registry = "https://ghcr.io"

    /// The next page of a tag list from its `Link` header; only a path on the same registry.
    public static func nextPage(link: String?) -> String? {
        guard let link else { return nil }
        for value in link.split(separator: ",") where value.contains(#"rel="next""#) {
            guard let open = value.firstIndex(of: "<"), let close = value[open...].firstIndex(of: ">") else { return nil }
            let target = value[value.index(after: open)..<close]
            return target.hasPrefix("/v2/") ? registry + target : nil
        }
        return nil
    }

    /// 1000 tags a page: a list longer than this many pages is not Cirrus'.
    public static let maxTagPages = 20

    /// The repository's tags through `fetch` (GET `url` with the bearer token -> body and `Link` header, nil = failed):
    /// an anonymous pull token, then every `tags/list` page. Nil when any step fails or the pages don't end.
    public static func readTags(fetch: (URL, String?) -> (data: Data, link: String?)?) -> [String]? {
        let repository = String(sourceRepository.drop { $0 != "/" }.dropFirst())
        guard let tokenURL = URL(string: "\(registry)/token?scope=repository:\(repository):pull"),
              let answer = fetch(tokenURL, nil), let token = parse(tokenResponse: answer.data) else { return nil }
        var next: String? = "\(registry)/v2/\(repository)/tags/list?n=1000"
        var tags: [String] = []
        for _ in 0..<maxTagPages {
            guard let page = next else { return tags }
            guard let url = URL(string: page), let answer = fetch(url, token), let list = parse(tagList: answer.data) else { return nil }
            tags += list
            next = nextPage(link: answer.link)
        }
        return next == nil ? tags : nil
    }

    /// The installed Xcode `text` names: a path (`.app` or its developer dir; read from disk when not listed), else a
    /// version or build matched as `.xcode-version` is.
    public static func xcode(matching text: String, in installed: [InstalledXcode], read: (String) -> InstalledXcode?) -> InstalledXcode? {
        if text.contains("/") {
            guard let app = XcodeInventory.appPath(developerDir: text) else { return nil }
            return installed.first { $0.path == app } ?? read(app)
        }
        return XcodeVersionFile.parse(text).flatMap { XcodeVersionFile.match($0, in: installed) }
    }

    /// The Xcode `xcodebuild -version` reports (the active one): its listed bundle (the active, then the selected one
    /// first) for the beta facts, else what the output says.
    public static func activeXcode(versionOutput: String, installed: [InstalledXcode]) -> InstalledXcode? {
        guard let build = VMPlan.xcodeBuild(versionOutput: versionOutput) else { return nil }
        let same = installed.filter { $0.build == build }
        if let listed = same.first(where: \.active) ?? same.first(where: \.selected) ?? same.first { return listed }
        return InstalledXcode(
            path: "", version: xcodeVersion(versionOutput: versionOutput) ?? "", build: build,
            beta: XcodeInventory.isBeta(build: build, name: "")
        )
    }

    /// The builds whose images `update` keeps: every installed Xcode's and the one it builds. Nil = keep every finished
    /// image: no Xcode found, or one whose build can't be read (nothing proves an image unneeded).
    public static func keptBuilds(installed: [InstalledXcode], building: String) -> Set<String>? {
        guard !installed.isEmpty, installed.allSatisfy({ !$0.build.isEmpty }) else { return nil }
        return Set(installed.map(\.build) + [building])
    }

    /// Of the local VMs, what `update` deletes (temporary clones, and golden images of a build not in `keep`; nil keeps
    /// every finished image) and what it spares because it is in use (`inUse` = locked image names).
    public static func updatePlan(names: [String], keep: Set<String>?, inUse: Set<String>) -> (delete: [String], inUse: [String]) {
        let superseded = names.filter { name in
            guard let build = build(ofImage: lockedImage(of: name)) else { return false }
            if name.hasSuffix(temporarySuffix) { return true }
            return keep.map { !$0.contains(build) } ?? false
        }.sorted()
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
