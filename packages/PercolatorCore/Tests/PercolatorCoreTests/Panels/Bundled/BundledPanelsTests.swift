import Foundation
import PercolatorPanelsKit
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Bundled panels (#1433, ADR 0053): the shipped folders (`packages/PercolatorCore/BundledPanels`) are plain panels the
/// script runner runs; the daemon mirrors them into the home at start and the catalog lists them as bundled.
@Suite(.timeLimit(.minutes(1))) struct BundledPanelsTests {
    private func manifest(_ folder: URL, _ name: String) throws -> PanelManifest {
        let data = try Data(contentsOf: folder.appending(path: name).appending(path: PanelManifest.fileName))
        return try PanelManifest.parse(data)
    }

    private static func quoted(_ value: JSONValue) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    /// A shipped folder with one panel of `files`.
    private func source(_ temp: TempDir, _ files: [String: String] = ["panel.json": #"{"panelAPI":1,"capabilities":[],"title":"A","run":["percolator-panels","a.js"]}"#, "a.js": "function render() {}"]) throws -> URL {
        let source = temp.url.appending(path: "shipped", directoryHint: .isDirectory)
        let panel = source.appending(path: "a", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: panel, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: panel.appending(path: name)) }
        return source
    }

    // MARK: - What ships

    @Test func everyShippedPanelRunsAScriptItCarries() throws {
        let names = BundledPanels.names(in: BundledPanels.sourceTree)
        #expect(names.contains("my-issues"))
        for name in names {
            let manifest = try manifest(BundledPanels.sourceTree, name)
            try #require(manifest.run.count == 2)
            #expect(manifest.run.first == PanelRunner.scriptRunnerName)
            let script = BundledPanels.sourceTree.appending(path: name).appending(path: manifest.run[1])
            #expect(FileManager.default.fileExists(atPath: script.path), "\(name) runs \(manifest.run[1]), which isn't in its folder")
            // Every verb its script names that needs declaring is declared (#1478), and nothing it never uses.
            let text = try String(contentsOf: script, encoding: .utf8)
            let used = Set(PanelCommand.Verb.allCases.filter { $0.needsCapability && text.contains(#"verb: "\#($0.rawValue)""#) })
            #expect(manifest.allowed == used, "\(name) declares \(manifest.capabilities)")
            #expect(manifest.unknownCapabilities.isEmpty)
        }
        let issues = try manifest(BundledPanels.sourceTree, "my-issues")
        #expect(issues.title == "My issues")
        // Silent props (#1486): opening it never stops at a form, and Settings starts from the texts the script falls back to.
        let props = try #require(issues.props)
        #expect(props.map(\.name) == ["askPrompt", "prompt"] && props.allSatisfy { $0.kind == .textarea && !$0.ask })
        let script = try String(contentsOf: BundledPanels.sourceTree.appending(path: "my-issues/my-issues.js"), encoding: .utf8)
        for (prop, constant) in zip(props, ["DEFAULT_ASK_PROMPT", "DEFAULT_PROMPT"]) {
            #expect(script.contains("const \(constant) = \(try Self.quoted(prop.defaultValue));"), "\(prop.name)")
        }
        #expect(issues.refresh != .none)
    }

    @Test func everyShippedPanelPrintsAValidTreeWhenOpened() throws {
        for name in BundledPanels.names(in: BundledPanels.sourceTree) {
            let manifest = try manifest(BundledPanels.sourceTree, name)
            let outcome = ScriptProgram.run(
                arguments: [manifest.run[1]], stdin: PrintedTree.input(), environment: [:],
                directory: BundledPanels.sourceTree.appending(path: name, directoryHint: .isDirectory), commands: FakeCommands())
            #expect(outcome.status == 0, "\(name): \(String(decoding: outcome.error, as: UTF8.self))")
            let tree = try JSONDecoder().decode(JSONValue.self, from: outcome.output)
            #expect(try PrintedTree.problems(tree).isEmpty)
            #expect(tree["panelAPI"] == .number(Double(manifest.panelAPI)))
        }
    }

    @Test func theAppsResourcesAreFoundFromTheDaemonsFolder() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let helpers = temp.url.appending(path: "Percolator.app/Contents/Helpers", directoryHint: .isDirectory)
        let shipped = temp.url.appending(path: "Percolator.app/Contents/Resources/bundled-panels", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shipped, withIntermediateDirectories: true)
        #expect(BundledPanels.source(in: [helpers])?.standardizedFileURL == shipped.standardizedFileURL)
        // Not in the app (swift run, tests): the source tree, in a debug build.
        #expect(BundledPanels.source(in: [temp.url.appending(path: "none")]) == BundledPanels.sourceTree)
    }

    // MARK: - Install

    @Test func installMirrorsEachPanelsFiles() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        #expect(try BundledPanels.install(from: BundledPanels.sourceTree, in: folder) == ["my-issues"])
        for file in ["panel.json", "my-issues.js"] {
            let installed = try Data(contentsOf: folder.appending(path: "my-issues").appending(path: file))
            #expect(installed == (try Data(contentsOf: BundledPanels.sourceTree.appending(path: "my-issues").appending(path: file))))
        }
        #expect(try manifest(folder, "my-issues").run == ["percolator-panels", "my-issues.js"])
    }

    @Test func installRewritesOnlyWhatChangedAndDropsRetiredFiles() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try source(temp)
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        #expect(try BundledPanels.install(from: source, in: folder) == ["a"])
        #expect(try BundledPanels.install(from: source, in: folder).isEmpty)
        // An update changes one file and drops another.
        try Data("function render() { return {} }".utf8).write(to: source.appending(path: "a/b.js"))
        try FileManager.default.removeItem(at: source.appending(path: "a/a.js"))
        #expect(try BundledPanels.install(from: source, in: folder) == ["a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "a").path).sorted() == ["b.js", "panel.json"])
        // A file edited in place is put back.
        try Data("edited".utf8).write(to: folder.appending(path: "a/b.js"))
        #expect(try BundledPanels.install(from: source, in: folder) == ["a"])
        #expect(try Data(contentsOf: folder.appending(path: "a/b.js")) == Data("function render() { return {} }".utf8))
    }

    @Test func onlyRegularFilesShipAndAPanelTooBigIsLeftOutAlone() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try source(temp)
        try FileManager.default.createDirectory(at: source.appending(path: "a/sub"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: source.appending(path: "a/link"), withDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        try BundledPanels.install(from: source, in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "a").path).sorted() == ["a.js", "panel.json"])
        // A folder without panel.json isn't a panel.
        try FileManager.default.createDirectory(at: source.appending(path: "notes"), withIntermediateDirectories: true)
        #expect(BundledPanels.names(in: source) == ["a"])

        // A second panel that is too big is left out (and its old copy removed); the first still installs.
        let big = source.appending(path: "b", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        try Data(#"{"panelAPI":1,"capabilities":[],"title":"B","run":["percolator-panels","b.js"]}"#.utf8).write(to: big.appending(path: "panel.json"))
        #expect(try BundledPanels.install(from: source, in: folder) == ["b"])
        try Data(count: BundledPanels.maxFileBytes + 1).write(to: big.appending(path: "b.js"))
        try Data("function render() { return {} }".utf8).write(to: source.appending(path: "a/a.js"))
        #expect(try BundledPanels.install(from: source, in: folder) == ["a"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a"])
    }

    @Test func installRemovesEverythingThatDoesntShip() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try source(temp)
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        let retired = folder.appending(path: "retired", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: retired.appending(path: PanelManifest.fileName))
        try Data("x".utf8).write(to: folder.appending(path: "notes.txt"))
        // A symlink in the folder is removed, never followed.
        let outside = temp.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside.appending(path: "keep"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: outside)

        try BundledPanels.install(from: source, in: folder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["a"])
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "keep").path))
    }

    @Test func symlinksInPlaceOfTheFolderAPanelOrAFileAreReplacedNeverFollowed() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try source(temp)
        let outside = temp.url.appending(path: "outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside.appending(path: "keep"))
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: outside)
        try BundledPanels.install(from: source, in: folder)
        #expect(PanelCatalog.isRealDirectory(folder))
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep"])

        // A panel folder, then a file, swapped for links.
        try FileManager.default.removeItem(at: folder.appending(path: "a"))
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "a"), withDestinationURL: outside)
        try BundledPanels.install(from: source, in: folder)
        #expect(PanelCatalog.isRealDirectory(folder.appending(path: "a")))
        let file = folder.appending(path: "a/a.js")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: source.appending(path: "a/a.js"))
        #expect(try BundledPanels.install(from: source, in: folder) == ["a"])
        let type = try FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        #expect(type == .typeRegular)
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path) == ["keep"])
    }

    @Test func aPanelFolderReplacedByAFileIsRewritten() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let source = try source(temp)
        let folder = temp.url.appending(path: "bundled-panels", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder.appending(path: "a"))
        try BundledPanels.install(from: source, in: folder)
        #expect(try manifest(folder, "a").title == "A")
    }

    // MARK: - Root

    @Test func theCatalogListsThemAsBundledAndAHostPanelReplacesOne() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        let root = try #require(BundledPanels.root(paths: paths, source: BundledPanels.sourceTree))
        #expect(root == paths.bundledPanels)
        let catalog = PanelCatalog(bundled: root, host: paths.panels)
        #expect(catalog.definitions(checkout: nil)["my-issues"]?.source == .bundled)

        let mine = paths.panels.appending(path: "my-issues", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mine, withIntermediateDirectories: true)
        try Data(#"{"panelAPI":1,"capabilities":[],"title":"Mine","run":"./run"}"#.utf8).write(to: mine.appending(path: PanelManifest.fileName))
        #expect(catalog.definitions(checkout: nil)["my-issues"]?.source == .host)
        #expect(catalog.scope(checkout: nil).first { $0.definition.name == "my-issues" }?.shadows == .bundled)
    }

    @Test func aFolderThatCantBeWrittenMeansNoBundledPanels() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let home = temp.url.appending(path: "home", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let paths = PercolatorPaths(root: home)
        // A home that can't be written: nothing can be installed, and the catalog gets no bundled root.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path) }
        #expect(BundledPanels.root(paths: paths, source: BundledPanels.sourceTree) == nil)
    }

    @Test func withoutAShippedFolderThereAreNoBundledPanels() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try BundledPanels.install(from: BundledPanels.sourceTree, in: paths.bundledPanels)
        #expect(BundledPanels.root(paths: paths, source: nil) == nil)
        // Folders left from a build that had them are removed.
        #expect(!FileManager.default.fileExists(atPath: paths.bundledPanels.path))
    }
}
