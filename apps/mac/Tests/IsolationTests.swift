import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite struct IsolationTests {
    @Test func theAppResolvesTheSameHomeAsItsDaemon() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let root = PercolatorHome.root(environment: [:], homeDirectory: home)
        #if DEBUG
        #expect(root.lastPathComponent == ".percolator-dev")
        #expect(DaemonIdentity.label.hasSuffix(".debug"))
        #else
        #expect(root.lastPathComponent == ".percolator")
        #expect(!DaemonIdentity.label.hasSuffix(".debug"))
        #endif
    }

    @Test func environmentOverridesBothConfigurations() {
        let root = PercolatorHome.root(environment: ["PERCOLATOR_HOME": "/tmp/x"])
        #expect(root.path == "/tmp/x")
    }

    @Test func bundleEmbedsTheDaemonAndItsLaunchAgentPlist() throws {
        // The unit tests are hosted by the app, so `Bundle.main` is the app bundle.
        let app = Bundle.main.bundleURL
        let helper = app.appending(path: DaemonIdentity.helperPath)
        #expect(FileManager.default.isExecutableFile(atPath: helper.path))
        let plist = app.appending(path: "Contents/Library/LaunchAgents/\(DaemonIdentity.plistName)")
        let data = try Data(contentsOf: plist)
        let object = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(object["Label"] as? String == DaemonIdentity.label)
        #expect(object["BundleProgram"] as? String == DaemonIdentity.helperPath)
        #expect(object["AssociatedBundleIdentifiers"] as? [String] == [Bundle.main.bundleIdentifier ?? ""])
        let keepAlive = try #require(object["KeepAlive"] as? [String: Bool])
        #expect(keepAlive == ["SuccessfulExit": false])
        #expect(object["ThrottleInterval"] as? Int == 2)
    }
}
