import Foundation
@testable import Slots
@testable import SlotsClient
import Testing

/// Fixture `.app` bundles: plists only (never an executable).
struct XcodeFixtures {
    let dir: URL

    static func temporary() throws -> XcodeFixtures {
        let raw = FileManager.default.temporaryDirectory.appending(path: "xcode-fixtures-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
        return XcodeFixtures(dir: URL(fileURLWithPath: XcodeInventory.canonical(raw.path), isDirectory: true))
    }

    func remove() { try? FileManager.default.removeItem(at: dir) }

    /// `<dir>/<folder>/<name>`; `version`/`build` nil = no `version.plist`.
    @discardableResult
    func app(
        _ name: String, folder: String = "Applications", version: String?, build: String?, identifier: String = XcodeInventory.bundleIdentifier,
        infoVersion: String? = nil
    ) throws -> String {
        let contents = dir.appending(path: "\(folder)/\(name)/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": identifier]
        if let infoVersion { info["CFBundleShortVersionString"] = infoVersion }
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        if let version, let build {
            let plist = ["CFBundleShortVersionString": version, "ProductBuildVersion": build]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appending(path: "version.plist"))
        }
        return dir.appending(path: "\(folder)/\(name)").path
    }
}

@Suite(.timeLimit(.minutes(1))) struct XcodeVersionTests {
    static func xcode(_ version: String, _ build: String, beta: Bool = false, number: Int? = nil, selected: Bool = false) -> InstalledXcode {
        InstalledXcode(path: "/A/Xcode-\(build).app", version: version, build: build, beta: beta, betaNumber: number, selected: selected)
    }

    static let installed = [
        xcode("27.2", "27B52", selected: true),
        xcode("27.1", "27A40"),
        xcode("27.3", "27C5050a", beta: true, number: 2),
        xcode("28.0", "28A5001d", beta: true),
        xcode("26.4.1", "26E252"),
    ]

    @Test func parsesVersionsBuildsAndMajors() {
        #expect(XcodeVersionFile.parse("27.2\n")?.kind == .version([27, 2], beta: false, betaNumber: nil))
        #expect(XcodeVersionFile.parse("# pinned\n\n  26.4.1  \n27")?.kind == .version([26, 4, 1], beta: false, betaNumber: nil))
        #expect(XcodeVersionFile.parse("27B52")?.kind == .build("27B52"))
        #expect(XcodeVersionFile.parse("27C5050a")?.kind == .build("27C5050a"))
        #expect(XcodeVersionFile.parse("27")?.kind == .major(27))
        for beta in ["27.3 beta 2", "27.3-beta.2", "27.3b2", "27.3 Beta 2", "27.3_beta_2"] {
            #expect(XcodeVersionFile.parse(beta)?.kind == .version([27, 3], beta: true, betaNumber: 2), "\(beta)")
        }
        #expect(XcodeVersionFile.parse("27.3 beta")?.kind == .version([27, 3], beta: true, betaNumber: nil))
        #expect(XcodeVersionFile.parse("28 beta")?.kind == .version([28], beta: true, betaNumber: nil))
        #expect(XcodeVersionFile.parse("27.3 beta 2")?.text == "27.3 beta 2")
        for garbage in ["", "\n# only a comment\n", "latest", "/Applications/Xcode.app", "27.2.1.4", "v27", "27.x"] {
            #expect(XcodeVersionFile.parse(garbage) == nil, "\(garbage)")
        }
    }

    @Test func matchesExactVersionBuildMajorAndBeta() throws {
        func match(_ text: String, in xcodes: [InstalledXcode] = Self.installed) throws -> String? {
            XcodeVersionFile.match(try #require(XcodeVersionFile.parse(text)), in: xcodes)?.build
        }
        #expect(try match("27.2") == "27B52")
        #expect(try match("27.2.0") == "27B52", "trailing zeros ignored")
        #expect(try match("26.4.1") == "26E252")
        #expect(try match("26.4") == nil)
        #expect(try match("27A40") == "27A40")
        #expect(try match("27A41") == nil)
        // A major alone: its newest release, never a beta.
        #expect(try match("27") == "27B52")
        #expect(try match("28") == nil)
        #expect(try match("26") == "26E252")
        // Betas: number checked only when both sides know it.
        #expect(try match("27.3 beta 2") == "27C5050a")
        #expect(try match("27.3 beta 3") == nil)
        #expect(try match("27.3 beta") == "27C5050a")
        #expect(try match("28.0 beta 4") == "28A5001d", "the bundle carries no number")
        #expect(try match("27.2 beta") == nil, "a beta wants a beta")
        // An exact version: a release before a beta of it, then the newest build.
        let both = [Self.xcode("27.3", "27C5050a", beta: true), Self.xcode("27.3", "27C60"), Self.xcode("27.3", "27C58")]
        #expect(try match("27.3", in: both) == "27C60")
        #expect(try match("27.3", in: [Self.xcode("27.3", "27C5050a", beta: true)]) == "27C5050a")
        #expect(try match("27.2", in: []) == nil)
        #expect(try match("27", in: []) == nil)
    }

    @Test func locatesTheNearestFileUpToTheCheckoutRoot() {
        let files: Set = ["/r/.xcode-version", "/r/a/b/.xcode-version", "/.xcode-version"]
        let exists = { files.contains($0) }
        #expect(XcodeVersionFile.locate(from: "/r/a/b/c", root: "/r", exists: exists) == "/r/a/b/.xcode-version")
        #expect(XcodeVersionFile.locate(from: "/r/a", root: "/r", exists: exists) == "/r/.xcode-version")
        #expect(XcodeVersionFile.locate(from: "/r", root: "/r", exists: exists) == "/r/.xcode-version")
        // Never above the root.
        #expect(XcodeVersionFile.locate(from: "/s/x", root: "/s", exists: exists) == nil)
        #expect(XcodeVersionFile.locate(from: "/rr/x", root: "/r", exists: exists) == nil)
        #expect(XcodeVersionFile.locate(from: "/x", root: "/", exists: exists) == "/.xcode-version")
    }

    @Test func shimChoicePrecedenceAndFailOpen() {
        let file = XcodeShimChoice.File.contents("27.1\n")
        var asked = 0
        let xcodes = { asked += 1; return Self.installed }
        // An explicit DEVELOPER_DIR wins: nothing read.
        #expect(XcodeShimChoice.resolve(environment: ["DEVELOPER_DIR": "/X.app"], file: { Issue.record("read"); return file }, xcodes: xcodes) == .init())
        #expect(asked == 0)
        // No file / an unreadable one: as it was, Xcodes never listed.
        #expect(XcodeShimChoice.resolve(environment: [:], file: { .none }, xcodes: xcodes) == .init())
        #expect(XcodeShimChoice.resolve(environment: ["DEVELOPER_DIR": ""], file: { .unreadable }, xcodes: xcodes) == .init())
        #expect(asked == 0)
        #expect(XcodeShimChoice.resolve(environment: [:], file: { file }, xcodes: xcodes) == .init(developerDir: "/A/Xcode-27A40.app/Contents/Developer"))
        // Not installed: the default plus one line.
        #expect(XcodeShimChoice.resolve(environment: [:], file: { .contents("27.3 beta 4") }, xcodes: xcodes)
            == .init(note: "xcslot: .xcode-version wants 27.3 beta 4, not installed; using 27.2"))
        #expect(XcodeShimChoice.resolve(environment: [:], file: { .contents("29") }, xcodes: { [] })
            == .init(note: "xcslot: .xcode-version wants 29, not installed; using the default Xcode"))
        #expect(XcodeShimChoice.resolve(environment: [:], file: { .contents(" latest \nx") }, xcodes: xcodes)
            == .init(note: "xcslot: .xcode-version 'latest' is not a version or build; using 27.2"))
        #expect(XcodeShimChoice.describe(Self.installed[2]) == "27.3 beta 2")
        #expect(XcodeShimChoice.describe(Self.installed[3]) == "28.0 beta")
    }

    @Test func ordersNewestFirst() {
        let sorted = Self.installed.sorted { XcodeOrder.older($1, $0) }.map(\.build)
        #expect(sorted == ["28A5001d", "27C5050a", "27B52", "27A40", "26E252"])
        // Same version: release after its beta, builds by train and number, not text.
        #expect(XcodeOrder.older(Self.xcode("27.3", "27C5050a", beta: true), Self.xcode("27.3", "27C9")))
        #expect(XcodeOrder.older(Self.xcode("27.3", "27C9"), Self.xcode("27.3", "27C10")))
        #expect(XcodeOrder.older(Self.xcode("27.10", "27Z1"), Self.xcode("27.9", "27Y1")) == false)
        // A build that isn't Apple's shape sorts after every well-formed one; a full tie falls back to the path.
        #expect(XcodeOrder.older(Self.xcode("27.3", "27C9"), Self.xcode("27.3", "custom")))
        #expect(XcodeOrder.buildKey("custom") == XcodeOrder.BuildKey(major: Int.max, train: "", number: 0, suffix: "custom"))
        let a = InstalledXcode(path: "/A/a.app", version: "27.2", build: "27B52"), b = InstalledXcode(path: "/A/b.app", version: "27.2", build: "27B52")
        #expect(XcodeOrder.older(b, a) && !XcodeOrder.older(a, b))
    }

    @Test func readsBundlesAndMergesTheSearch() throws {
        let fixtures = try XcodeFixtures.temporary()
        defer { fixtures.remove() }
        let release = try fixtures.app("Xcode.app", version: "27.2", build: "27B52")
        let beta = try fixtures.app("Xcode-27.3-beta-2.app", version: "27.3", build: "27C5050a")
        let renamedBeta = try fixtures.app("Xcode Beta.app", version: "28.0", build: "28A50")
        let old = try fixtures.app("Xcode-26.app", folder: "Other", version: nil, build: nil, infoVersion: "26.4")
        try fixtures.app("Other.app", version: "1.0", build: "1A1", identifier: "com.example.other")
        try fixtures.app("Broken.app", version: nil, build: nil)
        let link = fixtures.dir.appending(path: "Link.app").path
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: release)

        #expect(XcodeInventory.read(app: beta) == InstalledXcode(path: beta, version: "27.3", build: "27C5050a", beta: true, betaNumber: 2))
        #expect(XcodeInventory.read(app: renamedBeta)?.beta == true)
        #expect(XcodeInventory.read(app: renamedBeta)?.betaNumber == nil)
        #expect(XcodeInventory.read(app: old) == InstalledXcode(path: old, version: "26.4", build: ""))
        #expect(XcodeInventory.read(app: fixtures.dir.appending(path: "Applications/Other.app").path) == nil)
        #expect(XcodeInventory.read(app: fixtures.dir.appending(path: "Applications/Broken.app").path) == nil)
        #expect(XcodeInventory.read(app: fixtures.dir.appending(path: "Missing.app").path) == nil)

        let folder = fixtures.dir.appending(path: "Applications").path
        // Spotlight's hits first (a symlink and a duplicate collapse), then the folders.
        let candidates = [link, old, release] + XcodeInventory.apps(in: folder) + XcodeInventory.apps(in: "/nonexistent")
        let list = XcodeInventory.list(candidates: candidates, selected: release + "/Contents/Developer", active: beta)
        #expect(list.map(\.path) == [renamedBeta, beta, release, old])
        #expect(list.filter(\.selected).map(\.path) == [release])
        #expect(list.filter(\.active).map(\.path) == [beta])
        #expect(XcodeInventory.list(candidates: [release], selected: "/Library/Developer/CommandLineTools", active: nil).first?.selected == false)
    }

    @Test func developerDirsNameTheirApp() {
        #expect(XcodeInventory.appPath(developerDir: "/nonexistent/X.app/Contents/Developer") == "/nonexistent/X.app")
        #expect(XcodeInventory.appPath(developerDir: "/nonexistent/X.app/Contents/Developer/") == "/nonexistent/X.app")
        #expect(XcodeInventory.appPath(developerDir: "/nonexistent/X.app") == "/nonexistent/X.app")
        #expect(XcodeInventory.appPath(developerDir: "/Library/Developer/CommandLineTools") == nil)
    }
}
