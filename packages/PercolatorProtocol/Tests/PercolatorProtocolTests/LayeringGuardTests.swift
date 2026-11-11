import Foundation
import Testing

/// One-way layering (AGENTS.md): Protocol, Slots ← Core; Protocol ← Client ← UI ← app. Core and Client never depend on each other
/// (Core's tests may use Client). Reads manifests and sources from the source tree via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct LayeringGuardTests {
    /// `<repo>/` (the file is `<repo>/packages/PercolatorProtocol/Tests/PercolatorProtocolTests/LayeringGuardTests.swift`).
    static let repo: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // PercolatorProtocolTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // PercolatorProtocol
        .deletingLastPathComponent() // packages
        .deletingLastPathComponent() // <repo>

    /// What each package may depend on and import. Core's Package.swift lists Client for its test target only;
    /// its sources are held to the stricter import rule below.
    /// `PercolatorSlots` (#192) is a leaf whose library module is `Slots`; only Core may use it.
    static let allowedDependencies: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorSlots": [],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol", "PercolatorClient", "PercolatorSlots"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    static let allowedSourceImports: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorSlots": ["Slots"],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol", "Slots"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    /// Core's tool targets (#258, #431): `percolator-mcp`, `percolator-ui-harness` and their kits are daemon clients
    /// built in Core's package, so they import Protocol and Client like the app and never Core or Slots; nothing else in
    /// Core imports them, except Core's tests.
    static let coreToolTargets = ["PercolatorMCPKit", "percolator-mcp", "PercolatorUIHarnessKit", "percolator-ui-harness"]
    /// The sim worker kit (#288) imports no Percolator module at all; Core's tests may use it.
    static let simWorkerTargets = ["PercolatorSimWorkerKit", "percolator-sim-worker"]
    static let simWorkerKitAllowedImports: Set<String> = []
    static let allowedToolTargetImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorMCPKit", "PercolatorUIHarnessKit"]
    /// Module names the import parser collects besides `Percolator*`.
    static let otherGuardedModules: Set<String> = ["Slots"]
    static let allowedAppImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorUI"]
    /// Client apps (`apps/<name>`, ADR 0002) held to `allowedAppImports`, each with its own module names, which excuse
    /// only themselves. Mac: the app in each configuration (`@testable import Percolator_Dev` in the unit tests) and the
    /// menu bar helper (#110). iOS: the app in both configurations (`PRODUCT_MODULE_NAME`, #430).
    static let appModuleNames: [String: Set<String>] = [
        "mac": ["Percolator", "Percolator_Dev", "Percolator_Menu", "Percolator_Dev_Menu"],
        "ios": ["PercolatorIOS"],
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
        var blanker = SourceBlanker(chars: Array(source))
        blanker.code(untilClosingParen: false)
        return String(blanker.out)
    }

    /// The scanner behind `blankingCommentsAndStrings`: code is copied, everything else becomes spaces (newlines kept).
    struct SourceBlanker {
        let chars: [Character]
        var out: [Character] = []
        var i = 0

        static func blank(_ c: Character) -> Character { c == "\n" ? "\n" : " " }

        func at(_ k: Int) -> Character? { k < chars.count ? chars[k] : nil }

        /// Copies code; with `untilClosingParen` (an interpolation's body) stops at its unbalanced `)`.
        mutating func code(untilClosingParen: Bool) {
            var depth = 0
            while i < chars.count {
                let c = chars[i]
                if untilClosingParen, c == "(" { depth += 1 }
                if untilClosingParen, c == ")" {
                    if depth == 0 { return }
                    depth -= 1
                }
                if c == "/", at(i + 1) == "/" {
                    while i < chars.count, chars[i] != "\n" { out.append(" "); i += 1 }
                } else if c == "/", at(i + 1) == "*" {
                    blockComment()
                } else if c == "#" || c == "\"" {
                    var j = i
                    while at(j) == "#" { j += 1 }
                    if j > i, at(j) == "/" {
                        regex(hashes: j - i)
                    } else if at(j) == "\"" {
                        string(hashes: j - i)
                    } else {
                        out.append(c); i += 1 // `#if`, `#endif`, `#expect`
                    }
                } else if c == "/", startsRegex() {
                    regex(hashes: 0)
                } else {
                    out.append(c); i += 1
                }
            }
        }

        mutating func blockComment() {
            var depth = 0
            repeat {
                if chars[i] == "/", at(i + 1) == "*" {
                    depth += 1; out += [" ", " "]; i += 2
                } else if chars[i] == "*", at(i + 1) == "/" {
                    depth -= 1; out += [" ", " "]; i += 2
                } else { out.append(Self.blank(chars[i])); i += 1 }
            } while depth > 0 && i < chars.count
        }

        /// A `/` opens a regex literal when it is not an operator: followed by a non-blank (not `/`, `*`, `=`) and
        /// preceded by the start of an expression (line start, `(`, `,`, `:`, `=`, `[`, `{`, `!`, `&`, `|`, `?`, `return`).
        func startsRegex() -> Bool {
            guard let next = at(i + 1), !" \t\n/*=".contains(next) else { return false }
            var k = out.count - 1
            while k >= 0, out[k] == " " || out[k] == "\t" { k -= 1 }
            if k < 0 || "\n(,:=[{!&|?".contains(out[k]) { return true }
            return k >= 5 && String(out[(k - 5)...k]) == "return"
        }

        mutating func regex(hashes: Int) {
            var j = i + hashes + 1
            while j < chars.count, hashes > 0 || chars[j] != "\n" {
                if chars[j] == "\\" { j += 2; continue }
                if chars[j] == "/", (0..<hashes).allSatisfy({ at(j + 1 + $0) == "#" }) { j += 1 + hashes; break }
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
            while at(rest) == " " || at(rest) == "\t" { rest += 1 }
            let multiline = at(open + 1) == "\"" && at(open + 2) == "\"" && at(rest) == "\n"
            let quotes = multiline ? 3 : 1
            out += Array(repeating: " ", count: hashes + quotes)
            i = open + quotes
            while i < chars.count {
                if chars[i] == "\\", (0..<hashes).allSatisfy({ at(i + 1 + $0) == "#" }), let escaped = at(i + 1 + hashes) {
                    // An escape needs `hashes` hashes after the backslash in a raw string; `\(` opens an interpolation.
                    for _ in 0...(hashes + 1) { out.append(" ") }
                    i += hashes + 2
                    if escaped == "(" {
                        let mark = out.count
                        code(untilClosingParen: true)
                        for k in mark..<out.count { out[k] = Self.blank(out[k]) }
                        if i < chars.count { out.append(" "); i += 1 }
                    } else if escaped == "\n" {
                        out[out.count - 1] = "\n"
                    }
                    continue
                }
                let closeEnd = i + quotes + hashes
                if closeEnd <= chars.count,
                   chars[i..<(i + quotes)].allSatisfy({ $0 == "\"" }),
                   chars[(i + quotes)..<closeEnd].allSatisfy({ $0 == "#" }) {
                    out += Array(repeating: " ", count: quotes + hashes)
                    i = closeEnd
                    return
                }
                if !multiline, chars[i] == "\n" { return } // unterminated single-line string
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

    static func swiftFiles(under directory: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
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
        let skipped = package == "PercolatorCore" ? (Self.coreToolTargets + Self.simWorkerTargets).map { "packages/PercolatorCore/Sources/\($0)" } : []
        try Self.expectImports(
            in: "packages/\(package)/Sources", within: (Self.allowedSourceImports[package] ?? []).union([package]), skipping: skipped
        )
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
        if package == "PercolatorCore" { allowed.formUnion(["PercolatorClient", "PercolatorMCPKit", "PercolatorSimWorkerKit", "PercolatorUIHarnessKit"]) }
        try Self.expectImports(in: "packages/\(package)/Tests", within: allowed)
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

    /// Every Swift file under `apps/<app>` (sources, tests, UI tests, extensions). An app with a `project.yml` must have
    /// Swift files (else the walk passes silently); one without (iOS before #430) must have none.
    @Test(arguments: LayeringGuardTests.apps)
    func appSourcesAndTestsNeverImportCore(app: String) throws {
        let dir = Self.repo.appending(path: "apps/\(app)")
        #expect(FileManager.default.fileExists(atPath: dir.path), "apps/\(app) is missing")
        let hasProject = FileManager.default.fileExists(atPath: dir.appending(path: "project.yml").path)
        let files = Self.swiftFiles(under: dir)
        #expect(hasProject ? !files.isEmpty : files.isEmpty, "apps/\(app): project.yml \(hasProject), \(files.count) Swift files")
        for file in files {
            let extra = Self.disallowedAppImports(in: try String(contentsOf: file, encoding: .utf8), app: app)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    static func disallowedAppImports(in source: String, app: String) -> Set<String> {
        importedModules(in: source).subtracting(allowedAppImports).subtracting(appModuleNames[app] ?? [])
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

    static func projectPackages(in manifest: String) -> Set<String> {
        var found: Set<String> = []
        for line in manifest.split(separator: "\n") where line.contains("path: ../../packages/") {
            if let range = line.range(of: "packages/") {
                found.insert(String(line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }))
            }
        }
        return found
    }

    /// The Mac project must exist; iOS's is checked once its scaffold (#430) adds it (the walk above ties its Swift
    /// files to it).
    @Test(arguments: LayeringGuardTests.apps)
    func appProjectDependsOnlyOnAllowedPackages(app: String) throws {
        let manifest = Self.repo.appending(path: "apps/\(app)/project.yml")
        let exists = FileManager.default.fileExists(atPath: manifest.path)
        #expect(exists || app != "mac", "apps/\(app)/project.yml is missing")
        guard exists else { return }
        let found = Self.projectPackages(in: try String(contentsOf: manifest, encoding: .utf8))
        #expect(found.subtracting(Self.allowedAppImports).isEmpty, "apps/\(app)/project.yml references \(found.sorted())")
    }

    @Test func projectParserCatchesCoreAndSlots() {
        let manifest = """
            PercolatorUI:
              path: ../../packages/PercolatorUI
            PercolatorCore:
              path: ../../packages/PercolatorCore
            PercolatorSlots:
              path: ../../packages/PercolatorSlots
        """
        #expect(Self.projectPackages(in: manifest).subtracting(Self.allowedAppImports) == ["PercolatorCore", "PercolatorSlots"])
    }
}
