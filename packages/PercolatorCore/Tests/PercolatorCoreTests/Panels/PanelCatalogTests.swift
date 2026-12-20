import Foundation
import Testing
@testable import PercolatorCore

/// Finding panels (#1417, ADR 0050): bundled < host < project by name; project panels only with a checkout; folders that
/// aren't panels are skipped.
@Suite(.timeLimit(.minutes(1))) struct PanelCatalogTests {
    struct Rig {
        let temp: TempDir
        let catalog: PanelCatalog
        let checkout: URL

        static func make() throws -> Rig {
            let temp = try TempDir()
            let checkout = temp.url.appending(path: "repo", directoryHint: .isDirectory)
            let catalog = PanelCatalog(
                bundled: temp.url.appending(path: "bundled", directoryHint: .isDirectory),
                host: temp.url.appending(path: "home/panels", directoryHint: .isDirectory))
            return Rig(temp: temp, catalog: catalog, checkout: checkout)
        }

        @discardableResult
        func add(_ name: String, in root: URL, title: String? = nil) throws -> URL {
            let folder = root.appending(path: name, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let title {
                try Data(#"{"panelAPI":1,"capabilities":[],"title":"\#(title)","run":"./run"}"#.utf8).write(to: folder.appending(path: PanelManifest.fileName))
            }
            return folder
        }

        var project: URL { PanelCatalog.projectPanels(in: checkout) }
    }

    private func title(_ definition: PanelDefinition?) -> String? {
        guard case .success(let manifest)? = definition?.manifest else { return nil }
        return manifest.title
    }

    @Test func theProjectWinsOverTheHostAndTheHostOverBundled() throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.add("prs", in: try #require(rig.catalog.bundled), title: "Bundled")
        try rig.add("board", in: try #require(rig.catalog.bundled), title: "Board")
        try rig.add("prs", in: rig.catalog.host, title: "Host")
        try rig.add("issues", in: rig.catalog.host, title: "Issues")
        try rig.add("prs", in: rig.project, title: "Project")

        let all = rig.catalog.definitions(checkout: rig.checkout)
        #expect(all.keys.sorted() == ["board", "issues", "prs"])
        #expect(all["prs"]?.source == .project && title(all["prs"]) == "Project")
        #expect(all["issues"]?.source == .host && all["board"]?.source == .bundled)
        #expect(title(rig.catalog.definition(named: "prs", checkout: rig.checkout)) == "Project")
        #expect(rig.catalog.definition(named: "prs", checkout: rig.checkout)?.folder == rig.project.appending(path: "prs", directoryHint: .isDirectory))
    }

    @Test func aProjectPanelIsSeenOnlyFromItsCheckout() throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        try rig.add("local", in: rig.project, title: "Local")
        try rig.add("prs", in: rig.catalog.host, title: "Host")
        try rig.add("prs", in: rig.project, title: "Project")
        #expect(rig.catalog.definition(named: "local", checkout: nil) == nil)
        #expect(title(rig.catalog.definition(named: "prs", checkout: nil)) == "Host")
        let elsewhere = rig.temp.url.appending(path: "other", directoryHint: .isDirectory)
        #expect(rig.catalog.definitions(checkout: elsewhere).keys.sorted() == ["prs"])
    }

    @Test func whatIsntAPanelIsSkippedAndAMissingManifestIsShown() throws {
        let rig = try Rig.make()
        defer { rig.temp.remove() }
        let real = try rig.add("real", in: rig.temp.url, title: "Real")
        try FileManager.default.createDirectory(at: rig.catalog.host, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: rig.catalog.host.appending(path: "linked"), withDestinationURL: real)
        try Data().write(to: rig.catalog.host.appending(path: "file"))
        try rig.add(".hidden", in: rig.catalog.host, title: "Hidden")
        try rig.add("bare", in: rig.catalog.host)
        let manifestLink = try rig.add("sneaky", in: rig.catalog.host)
        try FileManager.default.createSymbolicLink(
            at: manifestLink.appending(path: PanelManifest.fileName), withDestinationURL: real.appending(path: PanelManifest.fileName))

        // A FIFO named panel.json reads as missing at once instead of blocking the open.
        let piped = try rig.add("piped", in: rig.catalog.host)
        #expect(mkfifo(piped.appending(path: PanelManifest.fileName).path, 0o600) == 0)

        let all = rig.catalog.definitions(checkout: nil)
        #expect(all.keys.sorted() == ["bare", "piped", "sneaky"])
        #expect(all["piped"]?.manifest == .failure(.missing))
        #expect(all["bare"]?.manifest == .failure(.missing))
        #expect(all["sneaky"]?.manifest == .failure(.missing))
        #expect(rig.catalog.definition(named: "linked", checkout: nil) == nil)
        #expect(rig.catalog.definition(named: "../real", checkout: nil) == nil)
        #expect(rig.catalog.definition(named: "none", checkout: nil) == nil)
    }
}
