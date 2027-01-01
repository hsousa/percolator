#if os(macOS)
import CryptoKit
import Foundation
import Testing
@testable import PercolatorClient

/// The file that lets a browser start the helper (#1709).
@Suite(.timeLimit(.minutes(1))) struct BrowserRegistrationTests {
    static let folders = BrowserFolder.grouping(ChromiumBrowser.all)
    static let helium = folders[0]

    private func registration(_ support: URL, app: String = "/Applications/Percolator.app", _ flavor: ExtensionFlavor = .release) -> BrowserRegistration {
        BrowserRegistration(support: support, helper: URL(filePath: "\(app)/Contents/Helpers/percolator-issue-link"), flavor: flavor)
    }

    private func withSupport(_ body: (URL) throws -> Void) throws {
        let support = HostFixtures.directory()
        defer { try? FileManager.default.removeItem(at: support) }
        try body(support)
    }

    @Test func turningOnWritesWhatTheBrowserReadsAndOffRemovesOnlyThat() throws {
        try withSupport { support in
            let registration = registration(support)
            #expect(!registration.isOn(Self.helium))
            try registration.turnOff(Self.helium)
            #expect(!FileManager.default.fileExists(atPath: support.path), "nothing is written before it is on")
            try registration.turnOn(Self.helium)
            #expect(registration.isOn(Self.helium))
            let folder = support.appending(path: "net.imput.helium/NativeMessagingHosts")
            let data = try Data(contentsOf: folder.appending(path: "com.butitworks.percolator.issues.json"))
            let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json["name"] as? String == "com.butitworks.percolator.issues")
            #expect(json["type"] as? String == "stdio")
            #expect(json["path"] as? String == "/Applications/Percolator.app/Contents/Helpers/percolator-issue-link")
            #expect(json["allowed_origins"] as? [String] == ["chrome-extension://obiokhikcladeplannobfjopkdhmnacn/"])
            try Data("{}".utf8).write(to: folder.appending(path: "com.other.json"))
            try registration.turnOff(Self.helium)
            #expect(!registration.isOn(Self.helium))
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["com.other.json"])
        }
    }

    @Test func anAppThatMovedRepairsOnlyWhatIsOn() throws {
        try withSupport { support in
            try registration(support, app: "/Users/me/Downloads/Percolator.app").turnOn(Self.helium)
            let moved = registration(support)
            moved.repair([Self.helium])
            #expect(try String(contentsOf: moved.file(in: Self.helium), encoding: .utf8).contains("\"/Applications/Percolator.app/"))
            #expect(Self.folders.dropFirst().allSatisfy { !moved.isOn($0) })
            try Data("broken".utf8).write(to: moved.file(in: Self.helium))
            moved.repair([Self.helium])
            #expect(try String(contentsOf: moved.file(in: Self.helium), encoding: .utf8).contains("allowed_origins"))
            try moved.turnOff(Self.helium)
            moved.repair([Self.helium])
            #expect(moved.isOn(Self.helium), "the browser's folder was emptied")
        }
    }

    @Test func debugAndReleaseShareNothing() throws {
        try withSupport { support in
            try registration(support, .debug).turnOn(Self.helium)
            #expect(!registration(support).isOn(Self.helium))
        }
        let (debug, release) = (ExtensionFlavor.debug, ExtensionFlavor.release)
        #expect(debug.hostName != release.hostName && debug.extensionID != release.extensionID && debug.scheme != release.scheme)
    }

    /// Brave reads Chrome's folder: one file serves both, so one switch does.
    @Test func browsersThatReadOneFolderGoTogether() {
        #expect(Self.folders.map { $0.browsers.map(\.id) } == [["helium"], ["chrome", "brave"], ["edge"], ["vivaldi"], ["arc"]])
        #expect(BrowserFolder.grouping(ChromiumBrowser.all.filter { $0.id == "brave" }).map(\.id) == ["Google/Chrome"])
        #expect(Self.folders[1].name.contains("Google Chrome") && Self.folders[1].name.contains("Brave"))
    }

    // MARK: The extension's own files

    static let source = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "helpers/chromium-extension")

    /// Chromium derives an unpacked extension's id from its manifest's key.
    @Test(arguments: [("release", ExtensionFlavor.release), ("debug", .debug)])
    func theIDsAreTheOnesTheKeysGive(_ name: String, _ flavor: ExtensionFlavor) throws {
        let text = try String(contentsOf: Self.source.appending(path: "keys/\(name).txt"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let key = try #require(Data(base64Encoded: text))
        let id = SHA256.hash(data: key).prefix(16).flatMap { [$0 >> 4, $0 & 15] }.map { Character(UnicodeScalar(UInt8(ascii: "a") + $0)) }
        #expect(String(id) == flavor.extensionID)
        let background = try String(contentsOf: Self.source.appending(path: "background.js"), encoding: .utf8)
        #expect(background.contains("\(flavor.extensionID): '\(flavor.hostName)'"))
    }

    @Test func theExtensionAsksForNothingButTheHelperOnGitHub() throws {
        let data = try Data(contentsOf: Self.source.appending(path: "manifest.json"))
        let manifest = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(manifest["permissions"] as? [String] == ["nativeMessaging"])
        #expect(manifest["host_permissions"] == nil && manifest["externally_connectable"] == nil && manifest["web_accessible_resources"] == nil)
        let scripts = try #require(manifest["content_scripts"] as? [[String: Any]])
        #expect(scripts.map { $0["matches"] as? [String] } == [["https://github.com/*"]])
        #expect(scripts.first?["js"] as? [String] == ["github.js", "section.js", "content.js"])
    }
}
#endif
