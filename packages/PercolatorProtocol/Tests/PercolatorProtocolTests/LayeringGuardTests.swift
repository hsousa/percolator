import Foundation
import Testing

/// One-way layering (AGENTS.md): Protocol, SlotsClient ← Core; Protocol ← Client ← UI ← app. Core and Client never depend on each other
/// (Core's tests may use Client). Reads manifests and sources from the source tree via `#filePath`.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct LayeringGuardTests {
    /// `<repo>/` (the file is `<repo>/packages/PercolatorProtocol/Tests/PercolatorProtocolTests/LayeringGuardTests.swift`).
    static let repo: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages
        .deletingLastPathComponent() // <repo>

    /// What each package may depend on and import. Core's Package.swift lists Client for its test target only;
    /// its sources are held to the stricter import rule below.
    /// `PercolatorSlots` (#192) is a leaf; of its libraries only `SlotsClient` (ADR 0030, the xcslot JSON API) may be used
    /// outside it, and only by Core. `Slots` (the store) never leaves the package.
    static let allowedDependencies: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorSlots": [],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol", "PercolatorClient", "PercolatorSlots"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    static let allowedSourceImports: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorSlots": ["Slots", "SlotsClient"],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol", "SlotsClient"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    /// Core's tool targets (#258, #431): `percolator-mcp`, `percolator-ui-harness`, their kits and `percolator-issue-link` (#1709) are daemon clients
    /// built in Core's package, so they import Protocol and Client like the app and never Core or Slots; nothing else in
    /// Core imports them, except Core's tests.
    static let coreToolTargets = ["PercolatorMCPKit", "percolator-mcp", "PercolatorUIHarnessKit", "percolator-ui-harness", "percolator-issue-link"]
    /// The sim worker kit (#288) imports no Percolator module at all; Core's tests may use it.
    static let simWorkerTargets = ["PercolatorSimWorkerKit", "percolator-sim-worker"]
    static let simWorkerKitAllowedImports: Set<String> = []
    /// The JavaScript panel runner (#1433, ADR 0053): a panel program like a person's, so Apple frameworks only (never
    /// Client: it never dials the daemon); the executable imports the kit. Core's tests may use it.
    static let panelsTargets = ["PercolatorPanelsKit", "percolator-panels"]
    static let panelsAllowedImports: Set<String> = ["PercolatorPanelsKit"]
    static let allowedToolTargetImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorMCPKit", "PercolatorUIHarnessKit"]
    /// The daemon database (ADR 0026, #998): `PercolatorStore` is the only module importing GRDB (the one third-party
    /// dependency outside PercolatorUI); Core imports `PercolatorStore`, never GRDB. Its tests (`PercolatorStoreTests`,
    /// own module: GRDB's operators slow every file of a module importing it) are the only test files that may import it.
    static let storeTarget = "PercolatorStore"
    static let storeAllowedImports: Set<String> = ["GRDB"]
    static let storeTestsDirectory = "packages/PercolatorCore/Tests/PercolatorStoreTests"
    /// Core's only remote packages.
    static let coreRemotePackages: Set<String> = ["SwiftLintPlugins", "GRDB.swift"]
    /// The daemon's terminal engine (ADR 0049, #1384): the `GhosttyVt` binary target (libghostty-vt) is declared in Core's
    /// manifest only, and `PercolatorVT` is the only module importing it (its tests import `PercolatorVT` only). Core
    /// imports `PercolatorVT`, never `GhosttyVt`; Protocol, Client, UI and the apps import neither.
    static let vtTarget = "PercolatorVT"
    static let vtBinaryTarget = "GhosttyVt"
    static let vtTestsDirectory = "packages/PercolatorCore/Tests/PercolatorVTTests"
    /// Module names the import parser collects besides `Percolator*`.
    static let otherGuardedModules: Set<String> = ["Slots", "SlotsClient", "GRDB", vtBinaryTarget]
    /// The demo host (#485): `PercolatorDemo` is a second target of Client's package (a stand-in daemon on the real wire);
    /// it imports Protocol and Client only, and only the iOS app links it.
    static let demoTarget = "PercolatorDemo"
    static let demoAllowedImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", demoTarget]
    static let allowedAppImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorUI"]
    /// Client apps (`apps/<name>`, ADR 0002) held to `allowedAppImports`, each with its own module names, which excuse
    /// only themselves. Mac: the app in each configuration (`@testable import Percolator_Dev` in the unit tests) and the
    /// menu bar helper (#110). iOS: the app in both configurations (`PRODUCT_MODULE_NAME`, #430).
    static let appModuleNames: [String: Set<String>] = [
        "mac": ["Percolator", "Percolator_Dev", "Percolator_Menu", "Percolator_Dev_Menu"],
        "ios": ["PercolatorCompanion"],
    ]
    static let apps = ["ios", "mac"]

    static let accessModifiers: Set<Substring> = ["public", "internal", "package", "private", "fileprivate"]
    static let importKinds: Set<Substring> = ["struct", "class", "enum", "protocol", "func", "var", "let", "typealias"]

    /// Every module named by an import statement: tolerates access modifiers, attributes, several statements per
    /// line, kind-qualified (`import struct Foo.Bar`) and submodule imports; ignores comments and string literals.
    static func importedModules(in source: String) -> Set<String> {
        var modules: Set<String> = []
        let code = blankingCommentsAndStrings(in: source)
        for statement in code.split(whereSeparator: { $0 == "\n" || $0 == ";" }) {
            var words = statement.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })[...]
            while let first = words.first, first.hasPrefix("@") || accessModifiers.contains(first) { words = words.dropFirst() }
            guard words.first == "import" else { continue }
            words = words.dropFirst()
            if let kind = words.first, importKinds.contains(kind), words.count > 1 { words = words.dropFirst() }
            guard let path = words.first, let module = path.split(separator: ".").first else { continue }
            if module.hasPrefix("Percolator") || otherGuardedModules.contains(String(module)) { modules.insert(String(module)) }
        }
        return modules
    }

    /// `source` with comments (`//`, nested `/* */`), string literals (plain, multi-line, raw, interpolations included)
    /// and regex literals (`/…/`, `#/…/#`) replaced by spaces; newlines are kept so line structure (and offsets) survive.
    static func blankingCommentsAndStrings(in source: String) -> String {
        var blanker = SourceBlanker(chars: Array(source.utf8))
        blanker.code(untilClosingParen: false)
        return String(decoding: blanker.out, as: UTF8.self)
    }

    /// The scanner behind `blankingCommentsAndStrings`: code is copied, everything else becomes spaces (newlines kept).
    /// Works on UTF-8 bytes (every delimiter is ASCII): by `Character` the guards' scans took most of their CPU (#1543).
    struct SourceBlanker {
        static let slash = UInt8(ascii: "/"), star = UInt8(ascii: "*"), hash = UInt8(ascii: "#"), quote = UInt8(ascii: "\"")
        static let open = UInt8(ascii: "("), close = UInt8(ascii: ")"), backslash = UInt8(ascii: "\\")
        static let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t"), newline = UInt8(ascii: "\n")
        static let notRegexStarts = Array(" \t\n/*=".utf8)
        static let expressionStarts = Array("\n(,:=[{!&|?".utf8)

        let chars: [UInt8]
        var out: [UInt8] = []
        var i = 0

        static func blank(_ c: UInt8) -> UInt8 { c == newline ? newline : space }

        func at(_ k: Int) -> UInt8? { k < chars.count ? chars[k] : nil }

        /// Copies code; with `untilClosingParen` (an interpolation's body) stops at its unbalanced `)`.
        mutating func code(untilClosingParen: Bool) {
            var depth = 0
            while i < chars.count {
                let c = chars[i]
                if untilClosingParen, c == Self.open { depth += 1 }
                if untilClosingParen, c == Self.close {
                    if depth == 0 { return }
                    depth -= 1
                }
                if c == Self.slash, at(i + 1) == Self.slash {
                    while i < chars.count, chars[i] != Self.newline { out.append(Self.space); i += 1 }
                } else if c == Self.slash, at(i + 1) == Self.star {
                    blockComment()
                } else if c == Self.hash || c == Self.quote {
                    var j = i
                    while at(j) == Self.hash { j += 1 }
                    if j > i, at(j) == Self.slash {
                        regex(hashes: j - i)
                    } else if at(j) == Self.quote {
                        string(hashes: j - i)
                    } else {
                        out.append(c); i += 1 // `#if`, `#endif`, `#expect`
                    }
                } else if c == Self.slash, startsRegex() {
                    regex(hashes: 0)
                } else {
                    out.append(c); i += 1
                }
            }
        }

        mutating func blockComment() {
            var depth = 0
            repeat {
                if chars[i] == Self.slash, at(i + 1) == Self.star {
                    depth += 1; out += [Self.space, Self.space]; i += 2
                } else if chars[i] == Self.star, at(i + 1) == Self.slash {
                    depth -= 1; out += [Self.space, Self.space]; i += 2
                } else { out.append(Self.blank(chars[i])); i += 1 }
            } while depth > 0 && i < chars.count
        }

        /// A `/` opens a regex literal when it is not an operator: followed by a non-blank (not `/`, `*`, `=`) and
        /// preceded by the start of an expression (line start, `(`, `,`, `:`, `=`, `[`, `{`, `!`, `&`, `|`, `?`, `return`).
        func startsRegex() -> Bool {
            guard let next = at(i + 1), !Self.notRegexStarts.contains(next) else { return false }
            var k = out.count - 1
            while k >= 0, out[k] == Self.space || out[k] == Self.tab { k -= 1 }
            if k < 0 || Self.expressionStarts.contains(out[k]) { return true }
            return k >= 5 && out[(k - 5)...k].elementsEqual("return".utf8)
        }

        mutating func regex(hashes: Int) {
            var j = i + hashes + 1
            while j < chars.count, hashes > 0 || chars[j] != Self.newline {
                if chars[j] == Self.backslash { j += 2; continue }
                if chars[j] == Self.slash, (0..<hashes).allSatisfy({ at(j + 1 + $0) == Self.hash }) { j += 1 + hashes; break }
                j += 1
            }
            j = min(j, chars.count)
            for k in i..<j { out.append(Self.blank(chars[k])) }
            i = j
        }

        /// `i` is at the literal's first `#` (or `"`). A `"""` opens a multi-line literal only when the line ends there.
        mutating func string(hashes: Int) {
            let open = i + hashes
            var rest = open + 3
            while at(rest) == Self.space || at(rest) == Self.tab { rest += 1 }
            let multiline = at(open + 1) == Self.quote && at(open + 2) == Self.quote && at(rest) == Self.newline
            let quotes = multiline ? 3 : 1
            out += Array(repeating: Self.space, count: hashes + quotes)
            i = open + quotes
            while i < chars.count {
                if chars[i] == Self.backslash, (0..<hashes).allSatisfy({ at(i + 1 + $0) == Self.hash }), let escaped = at(i + 1 + hashes) {
                    // An escape needs `hashes` hashes after the backslash in a raw string; `\(` opens an interpolation.
                    for _ in 0...(hashes + 1) { out.append(Self.space) }
                    i += hashes + 2
                    if escaped == Self.open {
                        let mark = out.count
                        code(untilClosingParen: true)
                        for k in mark..<out.count { out[k] = Self.blank(out[k]) }
                        if i < chars.count { out.append(Self.space); i += 1 }
                    } else if escaped == Self.newline {
                        out[out.count - 1] = Self.newline
                    }
                    continue
                }
                let closeEnd = i + quotes + hashes
                if closeEnd <= chars.count,
                   chars[i..<(i + quotes)].allSatisfy({ $0 == Self.quote }),
                   chars[(i + quotes)..<closeEnd].allSatisfy({ $0 == Self.hash }) {
                    out += Array(repeating: Self.space, count: quotes + hashes)
                    i = closeEnd
                    return
                }
                if !multiline, chars[i] == Self.newline { return } // unterminated single-line string
                out.append(Self.blank(chars[i])); i += 1
            }
        }
    }

    static func localPackageDependencies(in manifest: String) -> Set<String> {
        var result: Set<String> = []
        for line in manifest.split(separator: "\n") where line.contains(".package(path:") {
            if let range = line.range(of: "../") {
                let name = line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }
                result.insert(String(name))
            }
        }
        return result
    }

    /// Every `.swift` file under `directory`, never inside a `.build` folder (SwiftPM checkouts and intermediates: most
    /// of `packages/` on CI, #1234).
    static func swiftFiles(under directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        var files: [URL] = []
        while let url = enumerator.nextObject() as? URL {
            if url.lastPathComponent == ".build" {
                enumerator.skipDescendants()
            } else if url.pathExtension == "swift" {
                files.append(url)
            }
        }
        return files
    }

    @Test func importParserFindsGuardedModulesOnly() {
        let source = """
        import Foundation
        @testable import PercolatorCore
        import PercolatorClient.Something
        // import PercolatorUI
        let text = "import PercolatorProtocol"
        @testable import Slots
        import SlotsExtra
        """
        #expect(Self.importedModules(in: source) == ["PercolatorCore", "PercolatorClient", "Slots"])
    }

    @Test(arguments: [
        "public import PercolatorCore", "internal import PercolatorCore", "package import PercolatorCore",
        "private import PercolatorCore", "fileprivate import PercolatorCore", "@testable import PercolatorCore",
        "@_exported import PercolatorCore", "@preconcurrency public import PercolatorCore",
        "@_exported @testable public import PercolatorCore", "  \timport   PercolatorCore  ",
    ])
    func importParserHandlesModifiersAndAttributes(line: String) {
        #expect(Self.importedModules(in: line) == ["PercolatorCore"])
    }

    @Test func importParserHandlesSeveralStatementsPerLine() {
        #expect(Self.importedModules(in: "import PercolatorCore; import PercolatorClient") == ["PercolatorCore", "PercolatorClient"])
        #expect(Self.importedModules(in: "import Foundation;import PercolatorUI;") == ["PercolatorUI"])
        #expect(Self.importedModules(in: "let x = 1; import PercolatorCore") == ["PercolatorCore"])
        #expect(Self.importedModules(in: "let importPercolatorCore = 1") == [])
    }

    @Test(arguments: ["struct", "class", "enum", "protocol", "func", "var", "let", "typealias"])
    func importParserUsesTheModuleNotTheKindKeyword(kind: String) {
        #expect(Self.importedModules(in: "import \(kind) PercolatorCore.Bar") == ["PercolatorCore"])
        #expect(Self.importedModules(in: "public import \(kind) PercolatorClient.Bar.baz") == ["PercolatorClient"])
        #expect(Self.importedModules(in: "import \(kind) Foundation.Bar") == [])
    }

    @Test func importParserHandlesSubmodules() {
        #expect(Self.importedModules(in: "import PercolatorCore.Sub.Deeper") == ["PercolatorCore"])
    }

    @Test func importParserIgnoresCommentsAndStringLiterals() {
        let source = #"""
        /* import PercolatorCore
        /* nested */ import PercolatorClient */
        let a = """
        import PercolatorUI
        """
        let b = #"import PercolatorUI "quoted" "#
        let c = "say \"import PercolatorUI\"" // import PercolatorUI
        #if os(macOS)
        import PercolatorProtocol
        #endif
        """#
        #expect(Self.importedModules(in: source) == ["PercolatorProtocol"])
    }

    @Test func manifestParserFindsLocalPackages() {
        let manifest = """
            .package(path: "../PercolatorProtocol"),
            .package(path: "../PercolatorClient"),
            .package(url: "https://example.com/x.git", from: "1.0.0"),
        """
        #expect(Self.localPackageDependencies(in: manifest) == ["PercolatorProtocol", "PercolatorClient"])
    }

    @Test(arguments: ["PercolatorProtocol", "PercolatorSlots", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func packageManifestsStayWithinTheirLayer(package: String) throws {
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/\(package)/Package.swift"), encoding: .utf8)
        let extra = Self.localPackageDependencies(in: manifest).subtracting(Self.allowedDependencies[package] ?? [])
        #expect(extra.isEmpty, "\(package) depends on \(extra.sorted())")
    }

    @Test(arguments: ["PercolatorProtocol", "PercolatorSlots", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func packageSourcesImportOnlyLowerLayers(package: String) throws {
        var skipped = package == "PercolatorCore"
            ? (Self.coreToolTargets + Self.simWorkerTargets + Self.panelsTargets + [Self.storeTarget, Self.vtTarget]).map { "packages/PercolatorCore/Sources/\($0)" } : []
        if package == "PercolatorClient" { skipped.append("packages/PercolatorClient/Sources/\(Self.demoTarget)") }
        var allowed = (Self.allowedSourceImports[package] ?? []).union([package])
        if package == "PercolatorCore" { allowed.formUnion([Self.storeTarget, Self.vtTarget]) }
        try Self.expectImports(in: "packages/\(package)/Sources", within: allowed, skipping: skipped)
    }

    /// ADR 0030 (#1062): nothing outside `PercolatorSlots` imports `Slots`; Core's manifest takes `SlotsClient` and the
    /// `xcslot` executable (built beside the daemon and its tests) only.
    @Test func coreManifestNeverTakesTheSlotsLibrary() throws {
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/PercolatorCore/Package.swift"), encoding: .utf8)
        #expect(!manifest.contains(#".product(name: "Slots","#))
    }

    @Test func coreMayNotImportSlots() {
        let source = "import SlotsClient\n@testable import Slots\n"
        let allowed = (Self.allowedSourceImports["PercolatorCore"] ?? []).union(["PercolatorCore"])
        #expect(Self.importedModules(in: source).subtracting(allowed) == ["Slots"])
    }

    @Test func demoTargetImportsOnlyProtocolAndClient() throws {
        try Self.expectImports(in: "packages/PercolatorClient/Sources/\(Self.demoTarget)", within: Self.demoAllowedImports)
    }

    @Test func storeTargetImportsOnlyGRDB() throws {
        try Self.expectImports(in: "packages/PercolatorCore/Sources/\(Self.storeTarget)", within: Self.storeAllowedImports)
    }

    @Test func storeTestsImportOnlyTheStoreAndGRDB() throws {
        try Self.expectImports(in: Self.storeTestsDirectory, within: Self.storeAllowedImports.union([Self.storeTarget]))
    }

    @Test func coreMayNotImportGRDB() {
        let source = "import PercolatorStore\nimport GRDB\n"
        let allowed = (Self.allowedSourceImports["PercolatorCore"] ?? []).union(["PercolatorCore", Self.storeTarget])
        #expect(Self.importedModules(in: source).subtracting(allowed) == ["GRDB"])
    }

    @Test func vtTargetImportsOnlyGhosttyVt() throws {
        try Self.expectImports(in: "packages/PercolatorCore/Sources/\(Self.vtTarget)", within: [Self.vtBinaryTarget])
    }

    @Test func vtTestsImportOnlyTheWrapper() throws {
        try Self.expectImports(in: Self.vtTestsDirectory, within: [Self.vtTarget])
    }

    @Test func coreMayNotImportGhosttyVt() {
        let source = "import PercolatorVT\nimport GhosttyVt\n"
        let allowed = (Self.allowedSourceImports["PercolatorCore"] ?? []).union(["PercolatorCore", Self.storeTarget, Self.vtTarget])
        #expect(Self.importedModules(in: source).subtracting(allowed) == ["GhosttyVt"])
    }

    /// Binary targets: `GhosttyVt` in Core's manifest only, and nothing else anywhere.
    @Test(arguments: ["PercolatorProtocol", "PercolatorSlots", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func binaryTargetsStayInCore(package: String) throws {
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/\(package)/Package.swift"), encoding: .utf8)
        #expect(Self.binaryTargetNames(in: manifest) == (package == "PercolatorCore" ? [Self.vtBinaryTarget] : []))
    }

    @Test func binaryTargetParserReadsNames() {
        let manifest = """
            .binaryTarget(name: "GhosttyVt", url: "https://example.com/a.zip", checksum: "00"),
            .binaryTarget(
                name: "Other",
                path: "Other.xcframework"
            ),
            .target(name: "NotBinary"),
        """
        #expect(Self.binaryTargetNames(in: manifest) == ["GhosttyVt", "Other"])
    }

    /// The `name:` of every `.binaryTarget(...)`, however it is wrapped.
    static func binaryTargetNames(in manifest: String) -> Set<String> {
        Set(manifest.matches(of: #/\.binaryTarget\(\s*name:\s*"([^"]+)"/#).map { String($0.1) })
    }

    /// Third-party packages: GRDB only in Core's manifest (for `PercolatorStore`), and Core takes nothing else but the
    /// lint plugin.
    @Test(arguments: ["PercolatorProtocol", "PercolatorSlots", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func remotePackagesStayWhereAllowed(package: String) throws {
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/\(package)/Package.swift"), encoding: .utf8)
        let remote = Self.remotePackageNames(in: manifest)
        if package == "PercolatorCore" {
            #expect(remote == Self.coreRemotePackages)
        } else {
            #expect(!remote.contains("GRDB.swift"), "\(package) depends on GRDB")
        }
    }

    @Test func remotePackageParserReadsRepositoryNames() {
        let manifest = """
            .package(path: "../PercolatorProtocol"),
            .package(url: "https://github.com/groue/GRDB.swift", exact: "7.12.0"),
            .package(url: "https://github.com/SimplyDanny/SwiftLintPlugins.git", exact: "0.63.2"),
        """
        #expect(Self.remotePackageNames(in: manifest) == ["GRDB.swift", "SwiftLintPlugins"])
        let split = """
            .package(
                url: "https://github.com/groue/GRDB.swift.git",
                exact: "7.12.0"
            ),
        """
        #expect(Self.remotePackageNames(in: split) == ["GRDB.swift"])
    }

    /// `@_exported import GRDB` (or `public import GRDB`) would put GRDB's types and operators in every Core file; the
    /// same for `GhosttyVt` would hand Core the C API `PercolatorVT` wraps.
    @Test(arguments: [(storeTarget, "GRDB"), (vtTarget, vtBinaryTarget)])
    func wrapperNeverReexportsItsDependency(target: String, module: String) throws {
        let files = Self.swiftFiles(under: Self.repo.appending(path: "packages/PercolatorCore/Sources/\(target)"))
        #expect(!files.isEmpty, "\(target) has no Swift files")
        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!Self.reexports(module, in: source), "\(file.lastPathComponent) re-exports \(module)")
        }
    }

    @Test func reexportCheckFindsExportedAndPublicImports() {
        #expect(Self.reexports("GRDB", in: "@_exported import GRDB\n"))
        #expect(Self.reexports("GRDB", in: "public import GRDB\n"))
        #expect(!Self.reexports("GRDB", in: "import GRDB\n// @_exported import GRDB\ninternal import GRDB\n"))
        #expect(!Self.reexports("GhosttyVt", in: "@_exported import GRDB\n"))
    }

    static func reexports(_ module: String, in source: String) -> Bool {
        blankingCommentsAndStrings(in: source).split(separator: "\n").contains { line in
            let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard let index = words.firstIndex(of: "import"), words.index(after: index) < words.endIndex,
                  words[words.index(after: index)].split(separator: ".").first.map(String.init) == module else { return false }
            return words[..<index].contains { $0 == "@_exported" || $0 == "public" }
        }
    }

    /// The last path component (minus a `.git` suffix) of every `.package(url:)`, however it is wrapped.
    static func remotePackageNames(in manifest: String) -> Set<String> {
        Set(manifest.matches(of: #/\.package\(\s*url:\s*"([^"]+)"/#).map { match in
            var name = String(match.1.split(separator: "/").last ?? "")
            if name.hasSuffix(".git") { name.removeLast(4) }
            return name
        })
    }

    @Test(arguments: LayeringGuardTests.coreToolTargets)
    func coreToolTargetsImportOnlyProtocolAndClient(target: String) throws {
        try Self.expectImports(in: "packages/PercolatorCore/Sources/\(target)", within: Self.allowedToolTargetImports)
    }

    @Test(arguments: LayeringGuardTests.simWorkerTargets)
    func simWorkerTargetsImportNoPercolatorModule(target: String) throws {
        // The kit imports none; the executable imports only the kit.
        let allowed: Set<String> = target == "PercolatorSimWorkerKit" ? Self.simWorkerKitAllowedImports : ["PercolatorSimWorkerKit"]
        try Self.expectImports(in: "packages/PercolatorCore/Sources/\(target)", within: allowed)
    }

    @Test(arguments: LayeringGuardTests.panelsTargets)
    func panelsTargetsImportNoOtherPackage(target: String) throws {
        try Self.expectImports(in: "packages/PercolatorCore/Sources/\(target)", within: Self.panelsAllowedImports)
    }

    @Test func panelsTargetsMayNotImportProtocolClientOrCore() {
        let source = "import JavaScriptCore\nimport PercolatorProtocol\nimport PercolatorClient\nimport PercolatorCore\n"
        #expect(Self.importedModules(in: source).subtracting(Self.panelsAllowedImports) == ["PercolatorProtocol", "PercolatorClient", "PercolatorCore"])
    }

    @Test func simWorkerKitMayNotImportProtocol() {
        let source = "import Foundation\nimport PercolatorProtocol\nimport PercolatorSimWorkerKit\n"
        #expect(Self.importedModules(in: source).subtracting(Self.simWorkerKitAllowedImports) == ["PercolatorProtocol", "PercolatorSimWorkerKit"])
    }

    @Test func coreToolTargetsMayNotImportCore() {
        let source = "import PercolatorClient\nimport PercolatorMCPKit\nimport PercolatorCore\nimport Slots\n"
        #expect(Self.importedModules(in: source).subtracting(Self.allowedToolTargetImports) == ["PercolatorCore", "Slots"])
    }

    /// Tests follow the same rule, except Core's tests which may use Client and the MCP kit (AGENTS.md).
    @Test(arguments: ["PercolatorProtocol", "PercolatorSlots", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func packageTestsImportOnlyLowerLayers(package: String) throws {
        var allowed = (Self.allowedSourceImports[package] ?? []).union([package])
        if package == "PercolatorClient" { allowed.insert(Self.demoTarget) }
        if package == "PercolatorCore" {
            allowed.formUnion(["PercolatorClient", "PercolatorMCPKit", "PercolatorPanelsKit", "PercolatorSimWorkerKit", "PercolatorUIHarnessKit", Self.storeTarget, Self.vtTarget])
        }
        try Self.expectImports(
            in: "packages/\(package)/Tests", within: allowed,
            skipping: package == "PercolatorCore" ? [Self.storeTestsDirectory, Self.vtTestsDirectory] : []
        )
    }

    /// A package directory that yields no Swift files fails rather than silently passing. Files under `skipping`
    /// (repo-relative directories) are left to their own rule.
    static func expectImports(in relativePath: String, within allowed: Set<String>, skipping: [String] = []) throws {
        let skippedPaths = skipping.map { repo.appending(path: $0).standardizedFileURL.path + "/" }
        let files = swiftFiles(under: repo.appending(path: relativePath))
            .filter { file in !skippedPaths.contains { file.standardizedFileURL.path.hasPrefix($0) } }
        #expect(!files.isEmpty, "\(relativePath) has no Swift files")
        for file in files {
            let extra = importedModules(in: try String(contentsOf: file, encoding: .utf8)).subtracting(allowed)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    /// Every Swift file under `apps/<app>` (sources, tests, UI tests, extensions). An app with an Xcode project must have
    /// Swift files (else the walk passes silently); one without must have none. The project's package references are
    /// checked by `tools/ProjectFormatCheck` (ADR 0011).
    @Test(arguments: LayeringGuardTests.apps)
    func appSourcesAndTestsNeverImportCore(app: String) throws {
        let dir = Self.repo.appending(path: "apps/\(app)")
        #expect(FileManager.default.fileExists(atPath: dir.path), "apps/\(app) is missing")
        let hasProject = Self.hasXcodeProject(in: dir)
        let files = Self.swiftFiles(under: dir)
        #expect(hasProject ? !files.isEmpty : files.isEmpty, "apps/\(app): Xcode project \(hasProject), \(files.count) Swift files")
        for file in files {
            let extra = Self.disallowedAppImports(in: try String(contentsOf: file, encoding: .utf8), app: app)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    static func disallowedAppImports(in source: String, app: String) -> Set<String> {
        importedModules(in: source).subtracting(allowedAppImports).subtracting(appModuleNames[app] ?? [])
            .subtracting(app == "ios" ? [demoTarget] : [])
    }

    /// The iOS app (ADR 0002) gets the Mac app's rule: never Core, Slots, or the Core-package tool kits; the Mac
    /// app's module names don't excuse it.
    @Test func iosAppRuleRejectsCoreSlotsAndMacModules() {
        let source = "import PercolatorUI\nimport PercolatorCore\nimport Slots\nimport PercolatorMCPKit\nimport PercolatorUIHarnessKit\nimport Percolator_Dev\n"
        #expect(Self.disallowedAppImports(in: source, app: "ios") == ["PercolatorCore", "Slots", "PercolatorMCPKit", "PercolatorUIHarnessKit", "Percolator_Dev"])
    }

    /// The menu bar helper (#110) is held to the app's rule: its sources and `Shared` are walked, and its module names
    /// excuse only themselves, never Core.
    @Test func menuBarHelperSourcesAreCheckedAndCoreStaysRejected() throws {
        let app = Self.repo.appending(path: "apps/mac")
        let files = Self.swiftFiles(under: app).map(\.path)
        #expect(files.contains { $0.contains("/apps/mac/MenuBar/") }, "no menu bar helper sources were walked")
        #expect(files.contains { $0.contains("/apps/mac/Shared/") }, "no shared sources were walked")
        let source = "import PercolatorClient\nimport Percolator_Dev_Menu\nimport PercolatorCore\n"
        #expect(Self.disallowedAppImports(in: source, app: "mac") == ["PercolatorCore"])
    }

    @Test func onlyTheIOSAppMayImportTheDemo() {
        let source = "import PercolatorDemo\nimport PercolatorClient\n"
        #expect(Self.disallowedAppImports(in: source, app: "ios").isEmpty)
        #expect(Self.disallowedAppImports(in: source, app: "mac") == ["PercolatorDemo"])
    }

    /// A checked-in `<Name>.xcodeproj/project.xcproj` (ADR 0011) directly in `dir`.
    static func hasXcodeProject(in dir: URL) -> Bool {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return entries.contains { name in
            name.hasSuffix(".xcodeproj")
                && FileManager.default.fileExists(atPath: dir.appending(path: "\(name)/project.xcproj").path)
        }
    }

    /// The Mac app always has a project, so the import walk above can never pass vacuously for it.
    @Test func macAppHasACheckedInProject() {
        #expect(Self.hasXcodeProject(in: Self.repo.appending(path: "apps/mac")))
    }
}
