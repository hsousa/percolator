#if os(macOS)
import Darwin
import Foundation
import PercolatorClient
import Synchronization
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct FileQuarantineTests {
    typealias F = HostFixtures

    private struct Refused: Error {}

    private static func file() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "quarantine-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "tool.command")
        try Data("echo hi\n".utf8).write(to: url)
        return url
    }

    private static func defaults() -> UserDefaults {
        let name = "quarantine-tests-\(UUID().uuidString)"
        let suite = UserDefaults(suiteName: name)!
        suite.removePersistentDomain(forName: name)
        return suite
    }

    static func hasQuarantine(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0
    }

    /// The origin URL goes to LaunchServices' event store, not the xattr (it never reads back): checked via the seam.
    @Test func applySetsTheSystemQuarantineRecordAsADownloadByThisApp() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileQuarantine(origin: URL(string: "wss://studio.example.com:7443")!).apply(to: url)

        #expect(Self.hasQuarantine(url))
        let properties = try #require(try url.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties)
        #expect(properties[kLSQuarantineTypeKey as String] as? String == kLSQuarantineTypeOtherDownload as String)
        #expect(properties[kLSQuarantineAgentNameKey as String] as? String != nil)
    }

    @Test func applyHandsTheMarkerTheFileAndTheOrigin() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let origin = URL(string: "wss://studio.example.com:7443")!
        let marked = Mutex<[URL]>([])
        try FileQuarantine(origin: origin) { file, from in marked.withLock { $0 = [file, from] } }.apply(to: url)
        #expect(marked.withLock { $0 } == [url, origin])
    }

    @Test func anAlreadyQuarantinedFileIsNotMarkedAgain() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let origin = URL(string: "wss://studio.example.com")!
        try FileQuarantine(origin: origin).apply(to: url)
        let calls = Mutex(0)
        try FileQuarantine(origin: origin) { _, _ in calls.withLock { $0 += 1 } }.apply(to: url)
        #expect(calls.withLock { $0 } == 0)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func noOriginMarksNothing() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileQuarantine.none.apply(to: url)
        #expect(!Self.hasQuarantine(url))
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func aFileThatCantBeMarkedIsRemovedAndTheFailureNamesIt() throws {
        let url = try Self.file()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let quarantine = FileQuarantine(origin: URL(string: "wss://studio.example.com")!) { _, _ in throw Refused() }
        #expect(throws: FileQuarantine.Failure(name: "tool.command")) { try quarantine.apply(to: url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func theOriginKeepsOnlySchemeHostAndPort() {
        let origin = { (route: String) in FileQuarantine.origin(of: URL(string: route)!)?.absoluteString }
        #expect(origin("wss://user:pw@studio.example.com:7443/percolator?token=secret#frag") == "wss://studio.example.com:7443")
        #expect(origin("ws://192.168.1.4/x") == "ws://192.168.1.4")
        #expect(origin("wss://[fe80::1]:7443/p") == "wss://[fe80::1]:7443")
        #expect(origin("relative/path") == nil)
    }

    @Test func aRemoteHostGivesItsLastGoodRouteElseItsFirst() {
        let first = URL(string: "wss://studio.example.com/p?t=1")!
        let second = URL(string: "ws://10.0.0.2:7000/p")!
        var remote = RemoteHost(id: "h-00000001", name: "Studio", urls: [first, second])
        #expect(FileQuarantine.origin(of: remote)?.absoluteString == "wss://studio.example.com")
        remote.setLastGood(second)
        #expect(FileQuarantine.origin(of: remote)?.absoluteString == "ws://10.0.0.2:7000")
    }

    @Test func thisMacMarksNothingARemoteHostMarksUnlessSwitchedOff() throws {
        let hosts = F.hosts()
        let defaults = Self.defaults()
        let local = try #require(hosts.connection(for: .local))
        #expect(FileQuarantine.for(local, defaults: defaults).origin == nil)

        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        #expect(FileQuarantine.for(studio, defaults: defaults).origin?.absoluteString == "wss://studio.example.com")
        let id = try #require(studio.remote?.id)
        FileQuarantineSetting.set(false, for: id, defaults: defaults)
        #expect(FileQuarantine.for(studio, defaults: defaults).origin == nil)
        FileQuarantineSetting.set(true, for: id, defaults: defaults)
        #expect(FileQuarantine.for(studio, defaults: defaults).origin != nil)
    }

    @Test func theSwitchIsPerHostAndForgettingAHostTurnsItBackOn() {
        let defaults = Self.defaults()
        #expect(FileQuarantineSetting.isOn(for: "h-1", defaults: defaults))
        FileQuarantineSetting.set(false, for: "h-1", defaults: defaults)
        FileQuarantineSetting.set(false, for: "h-2", defaults: defaults)
        #expect(!FileQuarantineSetting.isOn(for: "h-1", defaults: defaults))
        FileQuarantineSetting.forget("h-1", defaults: defaults)
        #expect(FileQuarantineSetting.isOn(for: "h-1", defaults: defaults))
        #expect(!FileQuarantineSetting.isOn(for: "h-2", defaults: defaults))
        FileQuarantineSetting.forget("h-2", defaults: defaults)
        #expect(defaults.object(forKey: FileQuarantineSetting.storageKey) == nil)
    }
}
#endif
