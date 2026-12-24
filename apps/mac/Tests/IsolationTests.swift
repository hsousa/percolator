import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct IsolationTests {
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
        // #644: unthrottled by launchd (unspecified = light resource limits), so it outranks agent work, which runs at default (#1576).
        #expect(object["ProcessType"] as? String == "Interactive")
    }

    private func launchAgentPlist() throws -> [String: Any] {
        let plist = Bundle.main.bundleURL.appending(path: "Contents/Library/LaunchAgents/\(DaemonIdentity.plistName)")
        let data = try Data(contentsOf: plist)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func theDaemonIsStartedWithItsMenuBarHelper() throws {
        let object = try launchAgentPlist()
        #expect(object["BundleProgram"] as? String == DaemonIdentity.helperPath)
        // Relative to percolatord's own directory (Contents/Helpers): the plist can't know where the bundle is.
        // `--person-service`: the MachService the person rendezvous listens on (#489).
        #expect(object["ProgramArguments"] as? [String] == [
            "percolatord", "--menu-bar", DaemonIdentity.menuBarExecutablePath, "--person-service", DaemonIdentity.personServiceName,
        ])
        #expect(!DaemonIdentity.menuBarExecutablePath.hasPrefix("/"))
    }

    @Test func theMenuBarHelperIsEmbeddedWithThisConfigurationsIdentity() throws {
        let helpers = Bundle.main.bundleURL.appending(path: "Contents/Helpers")
        let helper = try #require(Bundle(url: helpers.appending(path: "\(DaemonIdentity.menuBarName).app")))
        #expect(helper.bundleIdentifier == DaemonIdentity.menuBarBundleID)
        #expect(helper.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true)
        #expect(FileManager.default.isExecutableFile(atPath: helpers.appending(path: DaemonIdentity.menuBarExecutablePath).path))
        // The embedded helper opens this app (the one it ships in).
        #expect(ContainingApp.url(ofHelper: helper.bundleURL)?.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL)
        #if DEBUG
        #expect(DaemonIdentity.menuBarName == "Percolator Dev Menu")
        #expect(DaemonIdentity.menuBarBundleID == "com.butitworks.percolator.debug.menubar")
        #else
        #expect(DaemonIdentity.menuBarName == "Percolator Menu")
        #expect(DaemonIdentity.menuBarBundleID == "com.butitworks.percolator.menubar")
        #endif
    }

    @Test func theMenuBarHelperNeverSharesTheAppsIdentity() {
        #expect(DaemonIdentity.menuBarBundleID != Bundle.main.bundleIdentifier)
        #expect(DaemonIdentity.menuBarBundleID.hasPrefix((Bundle.main.bundleIdentifier ?? "") + "."))
    }
}
