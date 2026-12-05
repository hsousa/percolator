import Foundation
import Testing

/// Committed resolved files (#1216): every package, tool, app project and the workspace commits its `Package.resolved`,
/// each agrees with its manifest's pins (`exact:` in `Package.swift`, `up-to-next-major-version` in `project.xcproj`),
/// and a dependency several of them resolve has one version and revision everywhere. CI fails when a resolution
/// rewrites one (`.github/workflows/ci.yml`). Bumping: `docs/internals/ci.md` Dependencies.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct PackageResolvedGuardTests {
    /// `<repo>/` (the file is `<repo>/packages/PercolatorProtocol/Tests/PercolatorProtocolTests/<this>.swift`).
    static let repo: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages
        .deletingLastPathComponent() // <repo>

    enum Requirement: Equatable {
        case exact(String)
        case upToNextMajor(String)
        /// Any other form (`from:`, `branch:`, `.upToNextMinor(…)`): a manifest pins exact or not at all.
        case unsupported(String)
    }

    struct Pin: Equatable {
        var version: String?
        var revision: String
    }

    /// One manifest (package, tool or app project) and what its resolved file holds (nil = no resolved file).
    struct Checked {
        var name: String
        var requirements: [String: Requirement]
        var unparsed: Int = 0
        /// Repo-relative directories of its local packages.
        var locals: [String] = []
        var resolved: [String: Pin]?
    }

    // MARK: Parsing

    /// SwiftPM's identity of a remote URL: last path component, lowercased, without `.git`.
    static func identity(of url: String) -> String {
        var last = url.split(separator: "/").last.map(String.init) ?? url
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last.lowercased()
    }

    /// `.package(url: "…", exact: "…")` pins of a `Package.swift`, by identity; `unparsed` = remote packages in another form.
    static func manifestRequirements(_ manifest: String) -> (requirements: [String: Requirement], unparsed: Int) {
        let text = uncommented(manifest)
        // Arguments may wrap and go on (`traits:`); `.upToNextMinor(from:)` and other forms don't match.
        let pattern = #/\.package\(\s*url:\s*"([^"]+)"\s*,\s*(\w+):\s*"([^"]+)"/#
        var requirements: [String: Requirement] = [:]
        for match in text.matches(of: pattern) {
            let (url, kind, value) = (String(match.1), String(match.2), String(match.3))
            requirements[identity(of: url)] = kind == "exact" ? .exact(value) : .unsupported("\(kind): \(value)")
        }
        let remote = text.matches(of: #/\.package\(\s*url:/#).count
        return (requirements, remote - text.matches(of: pattern).count)
    }

    /// Remote packages of a `project.xcproj` (ADR 0011), by identity.
    static func projectRequirements(_ text: String) -> (requirements: [String: Requirement], unparsed: Int) {
        let pattern = #/"repository":\s*"([^"]+)",\s*"version":\s*\{\s*"([\w-]+)":\s*"([^"]+)"/#
        var requirements: [String: Requirement] = [:]
        for match in text.matches(of: pattern) {
            let (url, kind, value) = (String(match.1), String(match.2), String(match.3))
            requirements[identity(of: url)] = switch kind {
            case "up-to-next-major-version": .upToNextMajor(value)
            case "exact-version", "exact": .exact(value)
            default: .unsupported("\(kind): \(value)")
            }
        }
        let remote = text.matches(of: #/"kind":\s*"remote"/#).count
        return (requirements, remote - text.matches(of: pattern).count)
    }

    /// A manifest without its whole-line `//` comments (a URL's `//` sits inside a string, so only line starts count).
    static func uncommented(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
    }

    /// `.package(path: "…")` paths of a `Package.swift`, as written (relative to its directory).
    static func manifestLocals(_ text: String) -> [String] {
        uncommented(text).matches(of: #/\.package\(\s*(?:name:\s*"[^"]*"\s*,\s*)?path:\s*"([^"]+)"/#).map { String($0.1) }
    }

    /// Local package paths of a `project.xcproj`, as written (relative to the folder holding the project).
    static func projectLocals(_ text: String) -> [String] {
        text.matches(of: #/"kind":\s*"local",\s*"path":\s*"([^"]+)"/#).map { String($0.1) }
    }

    /// `relative` resolved against the repo-relative `directory` (`..` and `.` folded).
    static func joined(_ directory: String, _ relative: String) -> String {
        var parts = directory.split(separator: "/").map(String.init)
        for part in relative.split(separator: "/") {
            switch part {
            case ".": continue
            case "..": _ = parts.popLast()
            default: parts.append(String(part))
            }
        }
        return parts.joined(separator: "/")
    }

    private struct ResolvedFile: Decodable {
        struct Entry: Decodable {
            struct State: Decodable {
                var revision: String
                var version: String?
            }
            var identity: String
            var state: State
        }
        var pins: [Entry]
    }

    static func resolvedPins(_ data: Data) throws -> [String: Pin] {
        let file = try JSONDecoder().decode(ResolvedFile.self, from: data)
        return Dictionary(file.pins.map { ($0.identity, Pin(version: $0.state.version, revision: $0.state.revision)) }) { first, _ in first }
    }

    /// `major.minor.patch` numbers of a version (pre-release/build suffix dropped); nil when not a version.
    static func numbers(_ version: String) -> [Int]? {
        let core = version.split(separator: "-", maxSplits: 1).first.map(String.init) ?? version
        let parts = core.split(separator: ".").map { Int($0) }
        guard parts.count == 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.compactMap { $0 }
    }

    // MARK: Rules

    /// Every problem found; empty = the resolved files agree with their pins and with each other.
    /// `resolvedOnly` = resolved files without pins of their own (the workspace).
    static func problems(_ checked: [Checked], resolvedOnly: [String: [String: Pin]?] = [:]) -> [String] {
        var problems: [String] = []
        for manifest in checked.sorted(by: { $0.name < $1.name }) {
            if manifest.unparsed > 0 {
                problems.append("\(manifest.name): \(manifest.unparsed) remote package(s) not pinned in a form this guard reads")
            }
            guard needsResolved(manifest.name, in: checked) else { continue }
            guard let resolved = manifest.resolved else {
                problems.append("\(manifest.name): no committed Package.resolved")
                continue
            }
            for (identity, requirement) in manifest.requirements.sorted(by: { $0.key < $1.key }) {
                let version = resolved[identity]?.version
                switch requirement {
                case .unsupported(let form):
                    problems.append("\(manifest.name): \(identity) is pinned `\(form)`, not exact")
                case .exact(let pinned) where version != pinned:
                    problems.append("\(manifest.name): \(identity) pinned \(pinned), resolved \(version ?? "nothing")")
                case .upToNextMajor(let minimum):
                    guard let low = numbers(minimum), let have = version.flatMap(numbers) else {
                        problems.append("\(manifest.name): \(identity) from \(minimum), resolved \(version ?? "nothing")")
                        continue
                    }
                    // A pre-release sorts before its release (SemVer): `2.10.0-beta` is below `from: 2.10.0`.
                    let preRelease = { (version: String) in version.contains("-") }
                    let below = have.lexicographicallyPrecedes(low)
                        || (have == low && preRelease(version ?? "") && !preRelease(minimum))
                    if have[0] != low[0] || below {
                        problems.append("\(manifest.name): \(identity) up to next major from \(minimum), resolved \(version ?? "")")
                    }
                default: break
                }
            }
        }
        for (name, resolved) in resolvedOnly.sorted(by: { $0.key < $1.key }) where resolved == nil {
            problems.append("\(name): no committed Package.resolved")
        }
        // One version and revision per dependency across every resolved file.
        var seen: [String: [(file: String, pin: Pin)]] = [:]
        let files = checked.compactMap { manifest in manifest.resolved.map { (manifest.name, $0) } }
            + resolvedOnly.compactMap { name, resolved in resolved.map { (name, $0) } }
        for (file, pins) in files {
            for (identity, pin) in pins { seen[identity, default: []].append((file, pin)) }
        }
        for (identity, uses) in seen.sorted(by: { $0.key < $1.key }) {
            let distinct = Set(uses.map { "\($0.pin.version ?? "-")@\($0.pin.revision)" })
            guard distinct.count > 1 else { continue }
            let list = uses.sorted { $0.file < $1.file }.map { "\($0.file) \($0.pin.version ?? $0.pin.revision)" }
            problems.append("\(identity) resolves differently: \(list.joined(separator: ", "))")
        }
        return problems
    }

    /// Whether a manifest reaches any remote package, itself or through its local packages (SwiftPM then writes a
    /// resolved file for it).
    static func needsResolved(_ name: String, in checked: [Checked], visiting: Set<String> = []) -> Bool {
        guard !visiting.contains(name), let manifest = checked.first(where: { $0.name == name }) else { return false }
        return !manifest.requirements.isEmpty || manifest.unparsed > 0
            || manifest.locals.contains { needsResolved($0, in: checked, visiting: visiting.union([name])) }
    }

    /// `.gitignore` lines that would keep a resolved file out of git (the iOS `configuration/` folder is no resolved file).
    static func ignoringLines(_ gitignore: String) -> [String] {
        gitignore.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { line in
            guard !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix("!") else { return false }
            // `.swiftpm/` (SwiftPM's local state at a package root) and Xcode's per-user `configuration/` hold none.
            let path = line.hasSuffix("/") ? String(line.dropLast()) : line
            if path == ".swiftpm" || path.hasSuffix("/configuration") { return false }
            let last = path.split(separator: "/").last.map(String.init) ?? path
            return path.lowercased().contains("resolved") || path.contains("swiftpm") || path.contains("xcshareddata")
                || path.contains("project.xcworkspace") || last.hasPrefix("Package.") || last.hasPrefix("Package*")
        }
    }

    // MARK: The repository

    static func directories(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: repo.appending(path: path).path)
            .filter { !$0.hasPrefix(".") }.sorted()
    }

    static func readResolved(_ path: String) throws -> [String: Pin]? {
        let url = repo.appending(path: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try resolvedPins(Data(contentsOf: url))
    }

    static func repositoryState() throws -> (checked: [Checked], resolvedOnly: [String: [String: Pin]?]) {
        var checked: [Checked] = []
        for root in ["packages", "tools"] {
            for name in try directories(root) {
                let manifest = repo.appending(path: "\(root)/\(name)/Package.swift")
                guard FileManager.default.fileExists(atPath: manifest.path) else { continue }
                let text = try String(contentsOf: manifest, encoding: .utf8)
                let (requirements, unparsed) = manifestRequirements(text)
                checked.append(Checked(name: "\(root)/\(name)", requirements: requirements, unparsed: unparsed,
                                       locals: manifestLocals(text).map { joined("\(root)/\(name)", $0) },
                                       resolved: try readResolved("\(root)/\(name)/Package.resolved")))
            }
        }
        for app in try directories("apps") {
            let dir = "apps/\(app)"
            guard let isDir = try? repo.appending(path: dir).resourceValues(forKeys: [.isDirectoryKey]).isDirectory, isDir else { continue }
            for project in try directories(dir) where project.hasSuffix(".xcodeproj") {
                let path = "\(dir)/\(project)"
                let text = try String(contentsOf: repo.appending(path: "\(path)/project.xcproj"), encoding: .utf8)
                let (requirements, unparsed) = projectRequirements(text)
                checked.append(Checked(name: path, requirements: requirements, unparsed: unparsed,
                                       locals: projectLocals(text).map { joined(dir, $0) },
                                       resolved: try readResolved("\(path)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")))
            }
        }
        var resolvedOnly: [String: [String: Pin]?] = [:]
        for workspace in try directories("apps") where workspace.hasSuffix(".xcworkspace") {
            let path = "apps/\(workspace)"
            // `updateValue`: subscript-assigning nil would drop the key, hiding a missing file.
            resolvedOnly.updateValue(try readResolved("\(path)/xcshareddata/swiftpm/Package.resolved"), forKey: path)
        }
        return (checked, resolvedOnly)
    }

    // MARK: Tests

    @Test func committedResolvedFilesAgreeWithPinsAndEachOther() throws {
        let (checked, resolvedOnly) = try Self.repositoryState()
        #expect(checked.contains { $0.name == "packages/PercolatorUI" && !$0.requirements.isEmpty })
        #expect(checked.contains { $0.name == "apps/mac/Percolator.xcodeproj" && $0.requirements["sparkle"] != nil })
        #expect(checked.contains { $0.name == "tools/ProjectFormatCheck" })
        #expect(checked.contains { $0.name == "apps/ios/PercolatorCompanion.xcodeproj" && $0.locals.contains("packages/PercolatorUI") })
        #expect(checked.contains { $0.name == "packages/PercolatorUI" && $0.locals.contains("packages/PercolatorClient") })
        #expect(resolvedOnly.keys.contains("apps/Percolator.xcworkspace"))
        let problems = Self.problems(checked, resolvedOnly: resolvedOnly)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func gitignoreKeepsResolvedFiles() throws {
        let gitignore = try String(contentsOf: Self.repo.appending(path: ".gitignore"), encoding: .utf8)
        #expect(Self.ignoringLines(gitignore).isEmpty, "\(Self.ignoringLines(gitignore))")
    }

    @Test func ignoringLinesFindsResolvedIgnores() {
        let text = """
            # Package.resolved is ignored
            packages/*/Package.resolved
            **/*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
            !apps/ios/X.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/
            apps/ios/X.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration/
            xcuserdata/
            .swiftpm/
            *.resolved
            **/swiftpm/
            xcshareddata
            Package.*
            """
        #expect(Self.ignoringLines(text) == [
            "packages/*/Package.resolved", "**/*.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/",
            "*.resolved", "**/swiftpm/", "xcshareddata", "Package.*",
        ])
    }

    @Test func parsesManifestPinsAndFlagsOtherForms() {
        let text = """
            .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.9.0"),
            .package(url: "https://github.com/a/Loose", from: "1.0.0"),
            .package(url: "https://github.com/a/Ranged", .upToNextMinor(from: "1.0.0")),
            .package(path: "../PercolatorProtocol"),
            // .package(url: "https://github.com/a/Commented", exact: "1.0.0"),
            .package(
                url: "https://github.com/a/Traits",
                exact: "2.0.0",
                traits: ["Fast"]
            ),
            """
        let (requirements, unparsed) = Self.manifestRequirements(text)
        #expect(requirements == ["swift-markdown": .exact("0.9.0"), "loose": .unsupported("from: 1.0.0"), "traits": .exact("2.0.0")])
        #expect(unparsed == 1)
        #expect(Self.manifestLocals(text) == ["../PercolatorProtocol"])
        let problems = Self.problems([Checked(name: "p", requirements: requirements, unparsed: unparsed,
                                              resolved: ["swift-markdown": Pin(version: "0.9.0", revision: "a"),
                                                         "traits": Pin(version: "2.0.0", revision: "t")])])
        #expect(problems == [
            "p: 1 remote package(s) not pinned in a form this guard reads",
            "p: loose is pinned `from: 1.0.0`, not exact",
        ])
    }

    @Test func parsesProjectPins() {
        let text = """
            "packages": [
              { "kind": "remote", "repository": "https://github.com/sparkle-project/Sparkle",
                "version": { "up-to-next-major-version": "2.10.0", }, },
              { "kind": "remote", "repository": "https://github.com/a/B", "version": { "branch": "main", }, },
              { "kind": "remote", "repository": "https://github.com/a/C", "revision": "abc", },
              { "kind": "local", "path": "../../packages/PercolatorClient", },
            ]
            """
        let (requirements, unparsed) = Self.projectRequirements(text)
        #expect(requirements == ["sparkle": .upToNextMajor("2.10.0"), "b": .unsupported("branch: main")])
        #expect(unparsed == 1)
        #expect(Self.projectLocals(text) == ["../../packages/PercolatorClient"])
    }

    @Test func localPathsJoinFromTheManifestDirectory() {
        #expect(Self.joined("apps/mac", "../../packages/PercolatorClient") == "packages/PercolatorClient")
        #expect(Self.joined("packages/PercolatorUI", "../PercolatorClient/") == "packages/PercolatorClient")
        #expect(Self.joined("packages/PercolatorUI", "./Vendor/X") == "packages/PercolatorUI/Vendor/X")
    }

    @Test func exactPinMismatchOrMissingIsAProblem() {
        let checked = [
            Checked(name: "packages/A", requirements: ["grdb.swift": .exact("7.12.0"), "swiftlintplugins": .exact("0.63.2")],
                    resolved: ["grdb.swift": Pin(version: "7.13.0", revision: "r")]),
        ]
        #expect(Self.problems(checked) == [
            "packages/A: grdb.swift pinned 7.12.0, resolved 7.13.0",
            "packages/A: swiftlintplugins pinned 0.63.2, resolved nothing",
        ])
    }

    @Test func upToNextMajorNeedsTheSameMajorAtOrAboveTheMinimum() {
        func check(_ version: String?) -> [String] {
            Self.problems([Checked(name: "app", requirements: ["sparkle": .upToNextMajor("2.10.0")],
                                   resolved: version.map { ["sparkle": Pin(version: $0, revision: "r")] } ?? [:])])
        }
        #expect(check("2.10.0").isEmpty)
        #expect(check("2.11.3").isEmpty)
        #expect(check("2.9.9") == ["app: sparkle up to next major from 2.10.0, resolved 2.9.9"])
        #expect(check("3.0.0") == ["app: sparkle up to next major from 2.10.0, resolved 3.0.0"])
        #expect(check(nil) == ["app: sparkle from 2.10.0, resolved nothing"])
        // A pre-release sorts before its release (SwiftPM, SemVer).
        #expect(check("2.10.0-beta.1") == ["app: sparkle up to next major from 2.10.0, resolved 2.10.0-beta.1"])
        #expect(check("2.11.0-beta.1").isEmpty)
    }

    @Test func missingResolvedFileIsAProblemWithAnyRemoteDependency() {
        let checked = [
            Checked(name: "packages/Pinned", requirements: ["grdb.swift": .exact("7.12.0")], resolved: nil),
            // Remote only through local packages (two hops): SwiftPM still resolves, so it still needs the file.
            Checked(name: "packages/Middle", requirements: [:], locals: ["packages/Pinned"], resolved: nil),
            Checked(name: "apps/a/A.xcodeproj", requirements: [:], locals: ["packages/Middle"], resolved: nil),
            Checked(name: "packages/LocalOnly", requirements: [:], locals: ["packages/Leaf"], resolved: nil),
            Checked(name: "packages/Leaf", requirements: [:], resolved: nil),
        ]
        #expect(Self.problems(checked, resolvedOnly: ["apps/W.xcworkspace": nil]) == [
            "apps/a/A.xcodeproj: no committed Package.resolved",
            "packages/Middle: no committed Package.resolved",
            "packages/Pinned: no committed Package.resolved",
            "apps/W.xcworkspace: no committed Package.resolved",
        ])
    }

    @Test func aDependencyResolvedDifferentlyAcrossFilesIsAProblem() {
        let lint = Pin(version: "0.63.2", revision: "l")
        let checked = [
            Checked(name: "packages/A", requirements: ["swiftlintplugins": .exact("0.63.2")],
                    resolved: ["swiftlintplugins": lint, "tree-sitter": Pin(version: "0.25.10", revision: "t1")]),
            Checked(name: "packages/B", requirements: ["swiftlintplugins": .exact("0.63.2")],
                    resolved: ["swiftlintplugins": lint, "tree-sitter": Pin(version: "0.25.9", revision: "t0")]),
        ]
        // Same version, other revision (a moved tag) counts too.
        let workspace = ["swiftlintplugins": Pin(version: "0.63.2", revision: "moved")]
        #expect(Self.problems(checked, resolvedOnly: ["apps/W.xcworkspace": workspace]) == [
            "swiftlintplugins resolves differently: apps/W.xcworkspace 0.63.2, packages/A 0.63.2, packages/B 0.63.2",
            "tree-sitter resolves differently: packages/A 0.25.10, packages/B 0.25.9",
        ])
    }

    @Test func readsAResolvedFile() throws {
        let json = """
            {"originHash":"x","pins":[{"identity":"grdb.swift","kind":"remoteSourceControl",
            "location":"https://github.com/groue/GRDB.swift","state":{"revision":"abc","version":"7.12.0"}},
            {"identity":"b","kind":"remoteSourceControl","location":"https://x/b","state":{"branch":"main","revision":"def"}}],
            "version":3}
            """
        #expect(try Self.resolvedPins(Data(json.utf8)) == [
            "grdb.swift": Pin(version: "7.12.0", revision: "abc"),
            "b": Pin(version: nil, revision: "def"),
        ])
        #expect(Self.identity(of: "https://github.com/groue/GRDB.swift") == "grdb.swift")
        #expect(Self.identity(of: "https://github.com/swiftlang/swift-markdown.git") == "swift-markdown")
    }
}
