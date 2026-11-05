import Foundation
import Testing

/// One-way layering (AGENTS.md): Protocol, Slots ← Core; Protocol ← Client ← UI ← app. Core and Client never depend on each other
/// (Core's tests may use Client). Reads manifests and sources from the source tree via `#filePath`.
@Suite struct LayeringGuardTests {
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
    /// Core's tool targets (#258): `percolator-mcp` and its kit are daemon clients built in Core's package, so they
    /// import Protocol and Client like the app and never Core or Slots; nothing else in Core imports them, except
    /// Core's tests.
    static let coreToolTargets = ["PercolatorMCPKit", "percolator-mcp"]
    /// The sim worker kit (#288) imports no Percolator module at all; Core's tests may use it.
    static let simWorkerTargets = ["PercolatorSimWorkerKit", "percolator-sim-worker"]
    static let simWorkerKitAllowedImports: Set<String> = []
    static let allowedToolTargetImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorMCPKit"]
    /// Module names the import parser collects besides `Percolator*`.
    static let otherGuardedModules: Set<String> = ["Slots"]
    static let allowedAppImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorUI"]
    /// The app's own module in each configuration (`@testable import Percolator_Dev` in the unit tests), and the menu
    /// bar helper's (#110).
    static let appModuleNames: Set<String> = ["Percolator", "Percolator_Dev", "Percolator_Menu", "Percolator_Dev_Menu"]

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

    /// `source` with comments (`//`, nested `/* */`) and string literal contents (plain, multi-line, raw) replaced by
    /// spaces; newlines are kept so line structure survives.
    static func blankingCommentsAndStrings(in source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        var i = 0
        func blank(_ c: Character) -> Character { c == "\n" ? "\n" : " " }
        while i < chars.count {
            let c = chars[i]
            if c == "/", i + 1 < chars.count, chars[i + 1] == "/" {
                while i < chars.count, chars[i] != "\n" { out.append(" "); i += 1 }
            } else if c == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                var depth = 0
                repeat {
                    if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" {
                        depth += 1; out += [" ", " "]; i += 2
                    } else if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "/" {
                        depth -= 1; out += [" ", " "]; i += 2
                    } else { out.append(blank(chars[i])); i += 1 }
                } while depth > 0 && i < chars.count
            } else if c == "#" || c == "\"" {
                var j = i
                while j < chars.count, chars[j] == "#" { j += 1 }
                let hashes = j - i
                guard j < chars.count, chars[j] == "\"" else { out.append(c); i += 1; continue } // `#if`, `#endif`
                let multiline = j + 2 < chars.count && chars[j + 1] == "\"" && chars[j + 2] == "\""
                let quotes = multiline ? 3 : 1
                out += Array(repeating: " ", count: hashes + quotes)
                i = j + quotes
                while i < chars.count {
                    if chars[i] == "\\" {
                        // Escapes need `hashes` hashes after the backslash in a raw string.
                        let escape = i + 1 + hashes
                        let isEscape = escape <= chars.count && chars[(i + 1)..<escape].allSatisfy { $0 == "#" }
                        if isEscape, escape < chars.count {
                            for k in i...escape { out.append(blank(chars[k])) }
                            i = escape + 1
                            continue
                        }
                    }
                    let closeEnd = i + quotes + hashes
                    if closeEnd <= chars.count,
                       chars[i..<(i + quotes)].allSatisfy({ $0 == "\"" }),
                       chars[(i + quotes)..<closeEnd].allSatisfy({ $0 == "#" }) {
                        out += Array(repeating: " ", count: quotes + hashes)
                        i = closeEnd
                        break
                    }
                    if !multiline, chars[i] == "\n" { break } // unterminated single-line string
                    out.append(blank(chars[i])); i += 1
                }
            } else {
                out.append(c); i += 1
            }
        }
        return String(out)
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
        if package == "PercolatorCore" { allowed.formUnion(["PercolatorClient", "PercolatorMCPKit", "PercolatorSimWorkerKit"]) }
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

    @Test func appSourcesAndTestsNeverImportCore() throws {
        let app = Self.repo.appending(path: "apps/mac")
        let files = Self.swiftFiles(under: app)
        #expect(!files.isEmpty, "apps/mac has no Swift files")
        for file in files {
            let imported = Self.importedModules(in: try String(contentsOf: file, encoding: .utf8))
            let extra = imported.subtracting(Self.allowedAppImports).subtracting(Self.appModuleNames)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    /// The menu bar helper (#110) is held to the app's rule: its sources and `Shared` are walked, and its module names
    /// excuse only themselves, never Core.
    @Test func menuBarHelperSourcesAreCheckedAndCoreStaysRejected() throws {
        let app = Self.repo.appending(path: "apps/mac")
        let files = Self.swiftFiles(under: app).map(\.path)
        #expect(files.contains { $0.contains("/apps/mac/MenuBar/") }, "no menu bar helper sources were walked")
        #expect(files.contains { $0.contains("/apps/mac/Shared/") }, "no shared sources were walked")
        let source = "import PercolatorClient\nimport Percolator_Dev_Menu\nimport PercolatorCore\n"
        let extra = Self.importedModules(in: source).subtracting(Self.allowedAppImports).subtracting(Self.appModuleNames)
        #expect(extra == ["PercolatorCore"])
    }

    @Test func appProjectDependsOnlyOnAllowedPackages() throws {
        let manifest = Self.repo.appending(path: "apps/mac/project.yml")
        #expect(FileManager.default.fileExists(atPath: manifest.path), "apps/mac/project.yml is missing")
        let text = try String(contentsOf: manifest, encoding: .utf8)
        var found: Set<String> = []
        for line in text.split(separator: "\n") where line.contains("path: ../../packages/") {
            if let range = line.range(of: "packages/") {
                found.insert(String(line[range.upperBound...].prefix { $0.isLetter || $0.isNumber }))
            }
        }
        #expect(found.subtracting(Self.allowedAppImports).isEmpty, "project.yml references \(found.sorted())")
        #expect(!found.contains("PercolatorCore"))
    }
}
