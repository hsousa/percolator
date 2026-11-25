import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RemoteConfigWriterTests {
    private let remote = ResolvedRemote(enabled: true, bind: ["127.0.0.1", "::1"], port: 8123, invitationOnly: true)

    private func object(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url), options: .json5Allowed) as? [String: Any])
    }

    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    /// Writes `remote` to `file`, which must be refused as `configFileInvalid` with the file's bytes untouched.
    private func expectInvalid(_ file: URL, message: String? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let before = try? Data(contentsOf: file)
        do {
            try RemoteConfigWriter(file: file).write(remote)
            Issue.record("expected a throw", sourceLocation: sourceLocation)
        } catch {
            #expect(error.code == .configFileInvalid, sourceLocation: sourceLocation)
            #expect(error.message.hasPrefix("config.json"), sourceLocation: sourceLocation)
            if let message { #expect(error.message == message, sourceLocation: sourceLocation) }
        }
        #expect((try? Data(contentsOf: file)) == before, sourceLocation: sourceLocation)
    }

    @Test func createsAMissingFilePrivate() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "nested/config.json")
        try RemoteConfigWriter(file: file).write(remote)
        let json = try object(file)
        #expect(Set(json.keys) == ["version", "remote"])
        let section = try #require(json["remote"] as? [String: Any])
        #expect(section["enabled"] as? Bool == true)
        #expect(section["bind"] as? [String] == ["127.0.0.1", "::1"])
        #expect(section["port"] as? Int == 8123)
        #expect(section["invitationOnly"] as? Bool == true)
        #expect(try mode(file) == 0o600)
        #expect(try mode(file.deletingLastPathComponent()) == 0o700)
    }

    /// #410: comments, key order, formatting and unrelated keys survive; only the four values change.
    @Test func keepsCommentsOrderAndOtherKeys() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        let text = """
        {
          // a comment
          "foo": 1,
          /* block */
          "claude": { "settings": "~/x.json" },
          "remote": {
            "port": 1111, // the port
            "future": "keep",
            "enabled": false,
            "bind": ["0.0.0.0"],
            "invitationOnly": false,
          },
          "zeta": [1, 2], // last
        }

        """
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try RemoteConfigWriter(file: file).write(remote)
        let expected = text
            .replacingOccurrences(of: "1111", with: "8123")
            .replacingOccurrences(of: "\"enabled\": false", with: "\"enabled\": true")
            .replacingOccurrences(of: "[\"0.0.0.0\"]", with: "[\"127.0.0.1\", \"::1\"]")
            .replacingOccurrences(of: "\"invitationOnly\": false", with: "\"invitationOnly\": true")
        #expect(try String(contentsOf: file, encoding: .utf8) == expected)
        #expect(try mode(file) == 0o600)
    }

    @Test func insertsMissingRemoteKeysIntoTheExistingFile() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        let text = "{\n  // mine\n  \"foo\": 1,\n  \"remote\": { \"enabled\": false }\n}\n"
        try Data(text.utf8).write(to: file)
        try RemoteConfigWriter(file: file).write(remote)
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(raw.hasPrefix("{\n  // mine\n  \"foo\": 1,\n"))
        let section = try #require(try object(file)["remote"] as? [String: Any])
        #expect(section["enabled"] as? Bool == true)
        #expect(section["port"] as? Int == 8123)
        #expect(section["bind"] as? [String] == ["127.0.0.1", "::1"])
        #expect(section["invitationOnly"] as? Bool == true)
    }

    @Test func keepsAnExistingFilesMode() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Data("{}".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
        try RemoteConfigWriter(file: file).write(remote)
        #expect(try mode(file) == 0o640)
    }

    @Test func sameValuesDoNotRewrite() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try RemoteConfigWriter(file: file).write(remote)
        let past = Date(timeIntervalSince1970: 1_000_000)
        try FileManager.default.setAttributes([.modificationDate: past], ofItemAtPath: file.path)
        let before = try FileManager.default.attributesOfItem(atPath: file.path)
        try RemoteConfigWriter(file: file).write(remote)
        let after = try FileManager.default.attributesOfItem(atPath: file.path)
        #expect(after[.systemFileNumber] as? UInt64 == before[.systemFileNumber] as? UInt64)
        #expect(after[.modificationDate] as? Date == past)
    }

    @Test func roundTripsThroughConfigLoader() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try RemoteConfigWriter(file: paths.configFile).write(remote)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.issues.isEmpty)
        #expect(loaded.config.remote == remote)
    }

    /// #967: `networks` is written while there are any and removed when there are none (a file that never had them stays
    /// as it was); it reads back through the loader.
    @Test func writesAndRemovesNetworks() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        var allowed = remote
        allowed.bind = []
        allowed.networks = ["tailscale", "10.6.10.0/24"]
        try RemoteConfigWriter(file: paths.configFile).write(allowed)
        #expect(try #require(try object(paths.configFile)["remote"] as? [String: Any])["networks"] as? [String] == ["tailscale", "10.6.10.0/24"])
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.issues.isEmpty)
        #expect(loaded.config.remote == allowed)
        allowed.networks = []
        allowed.bind = ["127.0.0.1"]
        try RemoteConfigWriter(file: paths.configFile).write(allowed)
        #expect(try #require(try object(paths.configFile)["remote"] as? [String: Any])["networks"] == nil)
    }

    /// The file is edited as text: values it can't hold as JSON are left as they are, not refused.
    @Test func leavesJSON5OnlyValuesElsewhereAlone() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Data("{\"x\": NaN, 'y': Infinity}".utf8).write(to: file)
        try RemoteConfigWriter(file: file).write(remote)
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(raw.hasPrefix("{\"x\": NaN, 'y': Infinity"))
        #expect((try object(file)["remote"] as? [String: Any])?["port"] as? Int == 8123)
    }

    // MARK: refusals (file untouched)

    @Test func unparseableFileIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Data("{ nope".utf8).write(to: file)
        try expectInvalid(file, message: "config.json isn't valid JSON5: not valid JSON5")
    }

    @Test func nonObjectTopLevelIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Data("[1, 2]".utf8).write(to: file)
        try expectInvalid(file)
    }

    @Test func nonObjectRemoteSectionIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        try Data("{\"remote\": true}".utf8).write(to: file)
        try expectInvalid(file, message: "config.json isn't valid JSON5: remote is not an object")
    }

    @Test func symlinkIsRefusedAndItsTargetUntouched() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "real.json")
        let original = Data("{\"foo\": 1}".utf8)
        try original.write(to: real)
        let link = temp.url.appending(path: "config.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        try expectInvalid(link, message: "config.json is a symbolic link; Percolator won't write through it")
        #expect(try Data(contentsOf: real) == original)

        let dangling = temp.url.appending(path: "dangling/config.json")
        try FileManager.default.createDirectory(at: dangling.deletingLastPathComponent(), withIntermediateDirectories: true)
        let gone = temp.url.appending(path: "gone.json")
        try FileManager.default.createSymbolicLink(at: dangling, withDestinationURL: gone)
        try expectInvalid(dangling)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
    }

    @Test func directoryIsRefused() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let directory = temp.url.appending(path: "config.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        try expectInvalid(directory)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func aParentThatIsAFileFailsAsInternalError() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let blocker = temp.url.appending(path: "home")
        let bytes = Data("not a directory".utf8)
        try bytes.write(to: blocker)
        do {
            try RemoteConfigWriter(file: blocker.appending(path: "config.json")).write(remote)
            Issue.record("expected a throw")
        } catch {
            #expect(error.code == .internalError)
            #expect(error.message.hasPrefix("Couldn't write config.json: "))
        }
        #expect(try Data(contentsOf: blocker) == bytes)
    }

    @Test func unreadableFileIsNotTreatedAsMissing() throws {
        guard geteuid() != 0 else { return }
        let temp = try TempDir()
        defer { temp.remove() }
        let file = temp.url.appending(path: "config.json")
        let bytes = Data("{\"foo\": 1}".utf8)
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        do {
            try RemoteConfigWriter(file: file).write(remote)
            Issue.record("expected a throw")
        } catch {
            #expect(error.code == .internalError)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try Data(contentsOf: file) == bytes)
    }
}
