import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Customize a bundled panel (#1430) through `RequestHandler`: the copy replaces the bundled one and remembers the version
/// it came from, a new bundled version is told, compared and kept or gone back from, and open tabs follow at once.
@Suite(.timeLimit(.minutes(1))) struct PanelCustomizeTests {
    typealias Rig = PanelServiceTests.Rig

    private let bundledManifest = #"{"panelAPI":1,"capabilities":[],"title":"Bundled","run":"./run"}"#

    /// A rig whose bundled `prs` runs the fake.
    private func rig() async throws -> Rig {
        let rig = try await Rig.make(bundled: true)
        try PanelFake.install(at: bundled(rig), manifest: bundledManifest)
        try write("one\ntwo\n", "a.js", in: bundled(rig))
        try rig.write(PanelFake.tree("One"), "out.json")
        return rig
    }

    private func bundled(_ rig: Rig) -> URL { rig.f.temp.url.appending(path: "bundled/prs", directoryHint: .isDirectory) }
    private func origin(_ rig: Rig) -> URL { rig.f.paths.panelOrigins.appending(path: "prs", directoryHint: .isDirectory) }
    private func trashed(_ rig: Rig) -> URL { rig.f.temp.url.appending(path: "trash/prs", directoryHint: .isDirectory) }

    private func write(_ text: String, _ name: String, in folder: URL) throws {
        try Data(text.utf8).write(to: folder.appending(path: name))
    }

    private func info(_ rig: Rig) async throws -> PanelInfo? {
        let response = await rig.handler.handle(.panelCatalog(PanelCatalogParams()))
        guard case .panels(let panels) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return panels.first { $0.name == "prs" }
    }

    @discardableResult
    private func customize(_ rig: Rig) async throws -> PanelInfo {
        let response = await rig.handler.handle(.panelCustomize(PanelBundledParams(panel: "prs")))
        guard case .panels(let panels) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return try #require(panels.first)
    }

    private func compare(_ rig: Rig) async throws -> PanelComparison {
        let response = await rig.handler.handle(.panelCompare(PanelBundledParams(panel: "prs")))
        guard case .panelComparison(let comparison) = response else { throw PanelServiceTests.Unexpected(response: response) }
        return comparison
    }

    private func reset(_ rig: Rig) async -> Response { await rig.handler.handle(.panelResetToBundled(PanelBundledParams(panel: "prs"))) }

    private func code(_ response: Response) -> ProtocolError.Code? {
        guard case .failure(let error) = response else { return nil }
        return error.code
    }

    @Test func customizeCopiesTheBundledPanelOverItsName() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        #expect(try await info(rig)?.customization == .bundled)
        let copy = try await customize(rig)
        #expect(copy.source == .host && copy.shadows == .bundled && copy.folder == rig.hostFolder.path && copy.customization == .customized)
        #expect(try PanelFolderHash.hash(of: rig.hostFolder) == PanelFolderHash.hash(of: bundled(rig)))

        // The person's own edits are no new bundled version.
        try write("mine\n", "a.js", in: rig.hostFolder)
        #expect(try await info(rig)?.customization == .customized)
        #expect(try await compare(rig).files.isEmpty)

        #expect(code(await rig.handler.handle(.panelCustomize(PanelBundledParams(panel: "prs")))) == .fileExists)
        #expect(try String(contentsOf: rig.hostFolder.appending(path: "a.js"), encoding: .utf8) == "mine\n")
        for name in ["nope", "../prs", ".hidden"] {
            #expect(code(await rig.handler.handle(.panelCustomize(PanelBundledParams(panel: name)))) == .panelNotFound, "\(name)")
        }
    }

    @Test func aNewBundledVersionIsToldComparedAndKept() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        try write("mine\n", "a.js", in: rig.hostFolder)
        try write("one\n2\n", "a.js", in: bundled(rig))
        try write("new\n", "b.js", in: bundled(rig))
        #expect(try await info(rig)?.customization == .outdated)

        // The bundled change only, never the copy's edits.
        let comparison = try await compare(rig)
        #expect(comparison.panel == "prs" && comparison.files.map(\.path) == ["a.js", "b.js"] && comparison.files.map(\.status) == [.modified, .added])
        #expect(comparison.files.first?.hunks.first?.lines.map(\.text) == ["one", "two", "2"])

        // It changed again while the sheet was up: what the person didn't see isn't kept.
        try write("three\n", "b.js", in: bundled(rig))
        let stale = PanelKeepCustomizedParams(panel: "prs", version: comparison.version)
        #expect(code(await rig.handler.handle(.panelKeepCustomized(stale))) == .invalidRequest)
        #expect(try await info(rig)?.customization == .outdated)

        let seen = PanelKeepCustomizedParams(panel: "prs", version: try await compare(rig).version)
        #expect(await rig.handler.handle(.panelKeepCustomized(seen)) == .accepted)
        #expect(try await info(rig)?.customization == .customized)
        #expect(try String(contentsOf: rig.hostFolder.appending(path: "a.js"), encoding: .utf8) == "mine\n")
        try write("four\n", "b.js", in: bundled(rig))
        #expect(try await compare(rig).files.map(\.path) == ["b.js"])
    }

    @Test func resetMovesTheCopyToTheTrash() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        #expect(code(await reset(rig)) == .panelNotFound)
        try await customize(rig)
        try write("mine\n", "a.js", in: rig.hostFolder)
        #expect(await reset(rig) == .accepted)
        #expect(try String(contentsOf: trashed(rig).appending(path: "a.js"), encoding: .utf8) == "mine\n")
        #expect(!PanelCopy.entryExists(rig.hostFolder))
        let back = try await info(rig)
        #expect(back?.source == .bundled && back?.customization == .bundled)

        // A Trash that refuses (the fake's already has a prs) keeps the copy and its origin.
        try await customize(rig)
        #expect(code(await reset(rig)) == .internalError)
        #expect(try await info(rig)?.customization == .customized)
    }

    @Test func aCopyMadeByHandCanOnlyBeReset() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.hostFolder)
        #expect(try await info(rig)?.customization == .replaced)
        #expect(code(await rig.handler.handle(.panelCompare(PanelBundledParams(panel: "prs")))) == .invalidRequest)
        #expect(code(await rig.handler.handle(.panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: "v")))) == .invalidRequest)
        #expect(await reset(rig) == .accepted)
        #expect(try await info(rig)?.source == .bundled)
    }

    @Test func aDamagedOriginReadsAsACopyMadeByHand() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        try FileManager.default.removeItem(at: origin(rig).appending(path: "panel.json"))
        #expect(try await info(rig)?.customization == .replaced)
        try FileManager.default.removeItem(at: origin(rig))
        try Data("x".utf8).write(to: origin(rig))
        #expect(try await info(rig)?.customization == .replaced)
    }

    /// Whether anything looked at the panels in between or not.
    @Test func aPanelMadeLaterUnderTheNameIsNoCopy() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        try FileManager.default.removeItem(at: rig.hostFolder)
        try PanelFake.install(at: rig.hostFolder)
        #expect(try await info(rig)?.customization == .replaced)
        #expect(code(await rig.handler.handle(.panelCompare(PanelBundledParams(panel: "prs")))) == .invalidRequest)
        // The next Customize records its own version over the one left behind.
        try FileManager.default.removeItem(at: rig.hostFolder)
        try write("newer\n", "a.js", in: bundled(rig))
        #expect(try await customize(rig).customization == .customized)
        #expect(try await compare(rig).files.isEmpty)
    }

    /// Moved off and back (a volume, the Trash's Put Back), with the panels listed in between.
    @Test func aCopyThatWasAwayStillTellsUpdates() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        let away = rig.f.temp.url.appending(path: "away", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: rig.hostFolder, to: away)
        #expect(try await info(rig)?.customization == .bundled)
        try write("newer\n", "a.js", in: bundled(rig))
        try FileManager.default.moveItem(at: away, to: rig.hostFolder)
        #expect(try await info(rig)?.customization == .outdated)
        #expect(try await compare(rig).files.map(\.path) == ["a.js"])
    }

    /// The daemon went between the two copies: the origin is there, the copy isn't.
    @Test func aCustomizeCutShortCanRunAgain() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try PanelCopy.copy(bundled(rig), to: rig.f.paths.panelOrigins, name: "prs", mark: "cut short")
        #expect(try await info(rig)?.customization == .bundled)
        #expect(try await customize(rig).customization == .customized)
    }

    /// One wins whole: its copy keeps its own origin.
    @Test func overlappingCustomizesLeaveOneCopyWithItsOrigin() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let codes = await withTaskGroup { group in
            for _ in 0..<8 {
                group.addTask { await rig.handler.handle(.panelCustomize(PanelBundledParams(panel: "prs"))) }
            }
            return await group.reduce(into: [ProtocolError.Code?]()) { $0.append(code($1)) }
        }
        #expect(codes.count { $0 == nil } == 1 && codes.count { $0 == .fileExists } == 7)
        #expect(try await info(rig)?.customization == .customized)
    }

    @Test func aBundledPanelThatNoLongerShipsLeavesTheCopyAlone() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        try FileManager.default.removeItem(at: bundled(rig))
        let left = try await info(rig)
        #expect(left?.source == .host && left?.customization == nil)
        #expect(code(await reset(rig)) == .panelNotFound)
        #expect(PanelCopy.entryExists(rig.hostFolder) && PanelCopy.entryExists(origin(rig)))
    }

    /// No origin, no copy: a copy that can't tell its version would never tell an update.
    @Test func anOriginThatCannotBeWrittenMakesNoCopy() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try Data().write(to: rig.f.paths.panelOrigins)
        #expect(code(await rig.handler.handle(.panelCustomize(PanelBundledParams(panel: "prs")))) == .internalError)
        #expect(!PanelCopy.entryExists(rig.hostFolder))
    }

    /// Keep Mine that can't write leaves the notice up, and its origin to compare with.
    @Test func aKeepThatCannotBeWrittenChangesNothing() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try await customize(rig)
        try write("newer\n", "a.js", in: bundled(rig))
        let version = try await compare(rig).version
        let origins = rig.f.paths.panelOrigins.path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: origins)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: origins) }
        #expect(code(await rig.handler.handle(.panelKeepCustomized(PanelKeepCustomizedParams(panel: "prs", version: version)))) == .internalError)
        #expect(try await info(rig)?.customization == .outdated)
    }

    /// The fake watcher never fires: only the requests themselves rerun the tab.
    @Test func openTabsFollowCustomizeKeepAndReset() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        let tab = try await rig.open()
        _ = try await rig.view(tab) { $0.customization == .bundled && !$0.running && $0.tree != nil }
        try await customize(rig)
        _ = try await rig.view(tab) { $0.customization == .customized && $0.folder == rig.hostFolder.path && !$0.running }

        try write("new\n", "b.js", in: bundled(rig))
        await rig.panels.rerun(PanelTabTarget(sessionID: rig.session.id, tabID: tab.id), trigger: .reload)
        _ = try await rig.view(tab) { $0.customization == .outdated && !$0.running }
        let runs = PanelFake.runs(in: rig.data)
        let seen = PanelKeepCustomizedParams(panel: "prs", version: try await compare(rig).version)
        #expect(await rig.handler.handle(.panelKeepCustomized(seen)) == .accepted)
        #expect(try await rig.view(tab).customization == .customized)
        #expect(PanelFake.runs(in: rig.data) == runs)

        #expect(await reset(rig) == .accepted)
        _ = try await rig.view(tab) { $0.customization == .bundled && $0.folder == bundled(rig).path && !$0.running }
    }

    @Test func aProjectPanelOfTheNameOffersNothing() async throws {
        let rig = try await rig()
        defer { rig.f.temp.remove() }
        try PanelFake.install(at: rig.projectFolder)
        let tab = try await rig.open()
        #expect(try await rig.view(tab) { $0.approval != nil }.customization == nil)
        let response = await rig.handler.handle(.panelCatalog(PanelCatalogParams(projectID: rig.session.projectID)))
        guard case .panels(let panels) = response else { throw PanelServiceTests.Unexpected(response: response) }
        #expect(panels.first?.customization == nil)
    }

    /// The daemon's real start: the next version's files replace the bundled ones, the origin stays.
    @Test func anUpdateInstalledAtStartMakesTheCopyOutdated() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let shipped = temp.url.appending(path: "shipped", directoryHint: .isDirectory)
        let panel = shipped.appending(path: "prs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: panel, withIntermediateDirectories: true)
        try write(bundledManifest, "panel.json", in: panel)
        func state() throws -> PanelCustomization? {
            let catalog = PanelCatalog(bundled: BundledPanels.root(paths: paths, source: shipped), host: paths.panels)
            let customizer = PanelCustomizer(catalog: catalog, origins: paths.panelOrigins, trash: PanelFake.trash(into: temp.url))
            let definition = try #require(catalog.definition(named: "prs", checkout: nil))
            if definition.source == .bundled { try customizer.customize("prs") }
            return customizer.customization(of: try #require(catalog.definition(named: "prs", checkout: nil)))
        }
        #expect(try state() == .customized)
        #expect(try state() == .customized)
        try write(bundledManifest.replacing("Bundled", with: "Newer"), "panel.json", in: panel)
        #expect(try state() == .outdated)
    }
}
