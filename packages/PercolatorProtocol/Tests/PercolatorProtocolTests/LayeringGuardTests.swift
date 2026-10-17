import Foundation
import Testing

/// One-way layering (AGENTS.md): Protocol ← Core, Client ← UI ← app. Core and Client never depend on each other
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
    static let allowedDependencies: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol", "PercolatorClient"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    static let allowedSourceImports: [String: Set<String>] = [
        "PercolatorProtocol": [],
        "PercolatorClient": ["PercolatorProtocol"],
        "PercolatorCore": ["PercolatorProtocol"],
        "PercolatorUI": ["PercolatorProtocol", "PercolatorClient"],
    ]
    static let allowedAppImports: Set<String> = ["PercolatorProtocol", "PercolatorClient", "PercolatorUI"]
    /// The app's own module in each configuration (`@testable import Percolator_Dev` in the unit tests).
    static let appModuleNames: Set<String> = ["Percolator", "Percolator_Dev"]

    static func importedModules(in source: String) -> Set<String> {
        var modules: Set<String> = []
        for line in source.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let words = trimmed.split(separator: " ", omittingEmptySubsequences: true)
            guard let importIndex = words.firstIndex(of: "import"), importIndex + 1 < words.count else { continue }
            // Only a leading `import X` / `@testable import X` is an import; skip anything after code.
            guard words[..<importIndex].allSatisfy({ $0.hasPrefix("@") }) else { continue }
            let module = String(words[importIndex + 1]).split(separator: ".").first.map(String.init) ?? ""
            if module.hasPrefix("Percolator") { modules.insert(module) }
        }
        return modules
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

    @Test func importParserFindsPercolatorModulesOnly() {
        let source = """
        import Foundation
        @testable import PercolatorCore
        import PercolatorClient.Something
        // import PercolatorUI
        let text = "import PercolatorProtocol"
        """
        #expect(Self.importedModules(in: source) == ["PercolatorCore", "PercolatorClient"])
    }

    @Test func manifestParserFindsLocalPackages() {
        let manifest = """
            .package(path: "../PercolatorProtocol"),
            .package(path: "../PercolatorClient"),
            .package(url: "https://example.com/x.git", from: "1.0.0"),
        """
        #expect(Self.localPackageDependencies(in: manifest) == ["PercolatorProtocol", "PercolatorClient"])
    }

    @Test(arguments: ["PercolatorProtocol", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func packageManifestsStayWithinTheirLayer(package: String) throws {
        let manifest = try String(contentsOf: Self.repo.appending(path: "packages/\(package)/Package.swift"), encoding: .utf8)
        let extra = Self.localPackageDependencies(in: manifest).subtracting(Self.allowedDependencies[package] ?? [])
        #expect(extra.isEmpty, "\(package) depends on \(extra.sorted())")
    }

    @Test(arguments: ["PercolatorProtocol", "PercolatorClient", "PercolatorCore", "PercolatorUI"])
    func packageSourcesImportOnlyLowerLayers(package: String) throws {
        let sources = Self.repo.appending(path: "packages/\(package)/Sources")
        let allowed = (Self.allowedSourceImports[package] ?? []).union([package])
        for file in Self.swiftFiles(under: sources) {
            let imported = Self.importedModules(in: try String(contentsOf: file, encoding: .utf8))
            let extra = imported.subtracting(allowed)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    @Test func appSourcesAndTestsNeverImportCore() throws {
        let app = Self.repo.appending(path: "apps/mac")
        for file in Self.swiftFiles(under: app) {
            let imported = Self.importedModules(in: try String(contentsOf: file, encoding: .utf8))
            let extra = imported.subtracting(Self.allowedAppImports).subtracting(Self.appModuleNames)
            #expect(extra.isEmpty, "\(file.lastPathComponent) imports \(extra.sorted())")
        }
    }

    @Test func appProjectDependsOnlyOnAllowedPackages() throws {
        let manifest = Self.repo.appending(path: "apps/mac/project.yml")
        guard FileManager.default.fileExists(atPath: manifest.path) else { return } // before Task 2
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
