import Foundation
import ProjectFormatCheck
import Testing

/// The checked-in app projects (ADR 0011): each `project.xcproj` is exactly what Xcode writes (hand edits must not drift
/// from it, or the next save in Xcode churns), and references only the packages an app may use.
@Suite(.timeLimit(.minutes(1))) struct ProjectFormatCheckTests {
    struct App: Sendable, CustomTestStringConvertible {
        let project: String
        let allowedPackages: Set<String>
        var testDescription: String { project }
    }

    /// Apps import Protocol, Client and UI only (root AGENTS.md Layout; the Swift-import side is
    /// `LayeringGuardTests.allowedAppImports`: change both together); SwiftLintPlugins lints; Sparkle is Mac-only.
    static let apps = [
        App(
            project: "apps/mac/Percolator.xcodeproj",
            allowedPackages: ["PercolatorProtocol", "PercolatorClient", "PercolatorUI", "SwiftLintPlugins", "Sparkle"]
        ),
        App(
            project: "apps/ios/PercolatorCompanion.xcodeproj",
            allowedPackages: ["PercolatorProtocol", "PercolatorClient", "PercolatorUI", "SwiftLintPlugins"]
        ),
    ]

    static let repo = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    static func projectData(_ app: App) throws -> Data {
        try Data(contentsOf: repo.appending(path: "\(app.project)/project.xcproj"))
    }

    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "xcproj", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    @Test(arguments: apps)
    func projectIsInCanonicalForm(app: App) throws {
        let problem = try ProjectFormatCheck.firstNonCanonicalLine(in: Self.projectData(app))
        #expect(problem == nil, "\(app.project)/project.xcproj is not what Xcode writes: \(problem ?? "")")
    }

    @Test(arguments: apps)
    func projectReferencesOnlyAllowedPackages(app: App) throws {
        let found = try ProjectFormatCheck.packageNames(in: Self.projectData(app))
        #expect(found.isSuperset(of: ["PercolatorProtocol", "PercolatorClient", "PercolatorUI"]), "found \(found.sorted())")
        #expect(found.subtracting(app.allowedPackages).isEmpty, "\(app.project) references \(found.sorted())")
    }

    /// `apps/Percolator.xcworkspace` opens both apps in one window: Xcode lets one open project own a local package, so
    /// the two projects open side by side report "Missing package product" in the second.
    @Test(arguments: apps)
    func workspaceListsTheProject(app: App) throws {
        let url = Self.repo.appending(path: "apps/Percolator.xcworkspace/contents.xcworkspacedata")
        let workspace = try String(contentsOf: url, encoding: .utf8)
        let relative = String(app.project.dropFirst("apps/".count))
        #expect(workspace.contains("location = \"group:\(relative)\""), "the workspace doesn't list \(app.project)")
    }

    @Test func canonicalFixturePasses() throws {
        let problem = try ProjectFormatCheck.firstNonCanonicalLine(in: Self.fixture("canonical"))
        #expect(problem == nil, "\(problem ?? "")")
    }

    /// The same project with one setting's spacing hand-edited: valid JSON5, not what Xcode writes.
    @Test func nonCanonicalEditFails() throws {
        let problem = try ProjectFormatCheck.firstNonCanonicalLine(in: Self.fixture("non-canonical"))
        #expect(problem?.hasPrefix("line ") == true, "got \(problem ?? "nil")")
    }

    @Test func missingTrailingNewlineFails() throws {
        var data = try Self.fixture("canonical")
        data.removeLast()
        let problem = try ProjectFormatCheck.firstNonCanonicalLine(in: data)
        #expect(problem?.hasSuffix("<end of file>, canonical: \"\"") == true, "got \(problem ?? "nil")")
    }

    /// A fixture that adds PercolatorCore (local) and a remote package: both named, both outside every app's allowlist.
    @Test func extraPackageReferenceIsReported() throws {
        let found = try ProjectFormatCheck.packageNames(in: Self.fixture("extra-package"))
        #expect(found == ["PercolatorUI", "PercolatorCore", "swift-collections"])
        for app in Self.apps {
            #expect(found.subtracting(app.allowedPackages) == ["PercolatorCore", "swift-collections"])
        }
    }

    @Test func malformedProjectThrows() {
        #expect(throws: (any Error).self) { try ProjectFormatCheck.canonicalForm(of: Data("{ \"targets\": 3 }".utf8)) }
    }
}
