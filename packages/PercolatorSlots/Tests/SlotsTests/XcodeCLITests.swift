import Foundation
@testable import Slots
@testable import SlotsClient
import Testing

/// `xcslot xcode list` and the shims' `.xcode-version` (ADR 0031) end to end. Xcodes are fixture bundles found only
/// through `XCSLOT_XCODE_DIRS` (no Spotlight); the fake `xcodebuild` is a symlink to `/bin/sh` (no new executable)
/// run as `xcodebuild -c '<script>' <action>`, recording its `DEVELOPER_DIR`.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct XcodeCLITests {
    struct Fixture {
        let box: CLISandbox
        let apps: URL
        let checkout: URL
        let bin: URL
        let release: String
        let beta: String

        init() throws {
            box = try CLISandbox()
            apps = try box.makeDir("apps")
            let fixtures = XcodeFixtures(dir: box.dir)
            release = try fixtures.app("Xcode.app", folder: "apps", version: "27.2", build: "27B52")
            beta = try fixtures.app("Xcode-27.3-beta-2.app", folder: "apps", version: "27.3", build: "27C5050a")
            checkout = try box.makeDir("repo")
            _ = try box.makeDir("repo/.git")
            _ = try box.makeDir("repo/sub/dir")
            bin = try box.makeDir("bin")
            try FileManager.default.createSymbolicLink(atPath: bin.appending(path: "xcodebuild").path, withDestinationPath: "/bin/sh")
        }

        var record: URL { box.dir.appending(path: "developer-dir") }

        func env(_ extra: [String: String] = [:]) -> [String: String] {
            ["XCSLOT_XCODE_DIRS": apps.path, "PATH": "\(bin.path):/usr/bin:/bin", "DEVELOPER_DIR": ""].merging(extra) { $1 }
        }

        /// `xcslot shim xcodebuild` from `cwd`: `action` `-version` passes through (exec), `build` queues (spawn).
        func shim(action: String, cwd: URL? = nil, env extra: [String: String] = [:]) async throws -> (dir: String?, stderr: String) {
            try? FileManager.default.removeItem(at: record)
            let script = "printf %s \"$DEVELOPER_DIR\" > '\(record.path)'"
            let (status, job) = try await box.run(["shim", "xcodebuild", "--", "-c", script, action], cwd: cwd ?? checkout, env: env(extra))
            #expect(status == 0, "\(job.stderr)")
            return (try? String(contentsOf: record, encoding: .utf8), job.stderr)
        }

        func pin(_ text: String, in dir: URL? = nil) throws {
            try text.write(to: (dir ?? checkout).appending(path: ".xcode-version"), atomically: true, encoding: .utf8)
        }
    }

    @Test func listsInstalledXcodesAsJSONAndText() async throws {
        let fixture = try Fixture()
        let (status, job) = try await fixture.box.run(["xcode", "list", "--json"], env: fixture.env(["DEVELOPER_DIR": fixture.beta + "/Contents/Developer"]))
        #expect(status == 0, "\(job.stderr)")
        let document = try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(job.stdout.utf8))
        #expect(document.api == 1)
        #expect(document.xcodes == [
            SlotsXcodes.Xcode(path: fixture.beta, version: "27.3", build: "27C5050a", beta: true, betaNumber: 2, active: true),
            SlotsXcodes.Xcode(path: fixture.release, version: "27.2", build: "27B52"),
        ])
        #expect(job.stdout.hasPrefix(#"{"api":1,"kind":"xcodes""#))

        let text = try await fixture.box.run(["xcode", "list"], env: fixture.env())
        #expect(text.status == 0)
        let lines = text.job.stdout.split(separator: "\n").map(String.init)
        #expect(lines.count == 2)
        #expect(lines.first?.contains("27.3 beta 2") == true && lines.first?.contains("27C5050a") == true && lines.first?.contains(fixture.beta) == true)
        #expect(lines.last?.contains("27B52") == true && lines.last?.contains(fixture.release) == true)

        #expect(try await fixture.box.run(["xcode", "list", "--json", "--api", "9"], env: fixture.env()).status == 64)
    }

    /// An active Xcode (`DEVELOPER_DIR`) outside every searched folder (an unindexed volume) is still listed.
    @Test func theActiveXcodeIsListedWhereverItLives() async throws {
        let fixture = try Fixture()
        let elsewhere = try XcodeFixtures(dir: fixture.box.dir).app("Xcode-27.4-beta-1.app", folder: "volume", version: "27.4", build: "27D5001a")
        let (status, job) = try await fixture.box.run(["xcode", "list", "--json"], env: fixture.env(["DEVELOPER_DIR": elsewhere + "/Contents/Developer"]))
        #expect(status == 0, "\(job.stderr)")
        let xcodes = try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(job.stdout.utf8)).xcodes
        #expect(xcodes.map(\.build) == ["27D5001a", "27C5050a", "27B52"])
        #expect(xcodes.first?.active == true && xcodes.first?.betaNumber == 1)
        // Already listed: once.
        let listed = try await fixture.box.run(["xcode", "list", "--json"], env: fixture.env(["DEVELOPER_DIR": fixture.release]))
        #expect(try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(listed.job.stdout.utf8)).xcodes.count == 2)
    }

    /// The real search (Spotlight + `/Applications` + `~/Applications`, read-only): whatever this Mac has, each entry is a
    /// readable Xcode bundle, listed once, newest first.
    @Test func theRealSearchListsReadableBundles() async throws {
        let fixture = try Fixture()
        let (status, job) = try await fixture.box.run(["xcode", "list", "--json"], env: fixture.env(["XCSLOT_XCODE_DIRS": ""]))
        #expect(status == 0, "\(job.stderr)")
        let xcodes = try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(job.stdout.utf8)).xcodes
        #expect(Set(xcodes.map(\.path)).count == xcodes.count)
        #expect(xcodes.allSatisfy { XcodeInventory.read(app: $0.path) != nil })
        #expect(xcodes == xcodes.sorted { XcodeOrder.older($1, $0) })
        #expect(xcodes.filter(\.active).isEmpty, "DEVELOPER_DIR is empty")
    }

    @Test func noXcodesListsNothing() async throws {
        let fixture = try Fixture()
        let empty = try fixture.box.makeDir("empty")
        let (status, job) = try await fixture.box.run(["xcode", "list", "--json"], env: fixture.env(["XCSLOT_XCODE_DIRS": empty.path]))
        #expect(status == 0)
        #expect(job.stdout.trimmingCharacters(in: .newlines) == #"{"api":1,"kind":"xcodes","xcodes":[]}"#)
        let text = try await fixture.box.run(["xcode", "list"], env: fixture.env(["XCSLOT_XCODE_DIRS": empty.path]))
        #expect(text.status == 0 && text.job.stdout.contains("no Xcode found"))
    }

    @Test func theShimHonoursTheNearestXcodeVersion() async throws {
        let fixture = try Fixture()
        try fixture.pin("27.3 beta 2\n")
        let deep = fixture.checkout.appending(path: "sub/dir")
        for action in ["-version", "build"] {
            let run = try await fixture.shim(action: action, cwd: deep)
            #expect(run.dir == fixture.beta + "/Contents/Developer", "\(action)")
            #expect(!run.stderr.contains(".xcode-version"))
        }
        // A nearer file wins; a build names its Xcode too.
        try fixture.pin("27B52", in: fixture.checkout.appending(path: "sub"))
        #expect(try await fixture.shim(action: "build", cwd: deep).dir == fixture.release + "/Contents/Developer")
        // A major alone: its newest release.
        try fixture.pin("27")
        #expect(try await fixture.shim(action: "-version").dir == fixture.release + "/Contents/Developer")
    }

    @Test func explicitDeveloperDirWinsAndMissingXcodesFailOpen() async throws {
        let fixture = try Fixture()
        try fixture.pin("27.2")
        let explicit = try await fixture.shim(action: "build", env: ["DEVELOPER_DIR": "/Explicit.app/Contents/Developer"])
        #expect(explicit.dir == "/Explicit.app/Contents/Developer")
        // Not installed: the default Xcode (DEVELOPER_DIR left unset) and one line.
        try fixture.pin("27.4")
        for action in ["-version", "build"] {
            let missing = try await fixture.shim(action: action)
            #expect(missing.dir == "", "\(action)")
            #expect(missing.stderr.components(separatedBy: ".xcode-version").count == 2, "\(missing.stderr)")
            #expect(missing.stderr.contains("xcslot: .xcode-version wants 27.4, not installed; using "))
        }
        // No file (outside the checkout: the box itself has no `.git` above it to reach `repo/`), or an unreadable one.
        let outside = try fixture.box.makeDir("elsewhere")
        let none = try await fixture.shim(action: "build", cwd: outside)
        #expect(none.dir == "" && none.stderr.isEmpty, "\(none.stderr)")
        try fixture.pin("27.2")
        #expect(chmod(fixture.checkout.appending(path: ".xcode-version").path, 0) == 0)
        let unreadable = try await fixture.shim(action: "-version")
        #expect(unreadable.dir == "" && !unreadable.stderr.contains(".xcode-version"))
    }
}
