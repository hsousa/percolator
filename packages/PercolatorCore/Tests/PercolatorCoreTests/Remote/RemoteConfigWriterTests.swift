import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct RemoteConfigWriterTests {
    private let remote = ResolvedRemote(enabled: true, bind: ["127.0.0.1", "::1"], port: 8123, invitationOnly: true)

    private func object(_ url: URL) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func mode(_ url: URL) throws -> Int {
        ((try FileManager.default.attributesOfItem(atPath: url.path))[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    @Test func createsAMissingFileWithOnlyRemote() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "nested/config.json")
        try RemoteConfigWriter(file: file).write(remote)
        let json = try object(file)
        #expect(Set(json.keys) == ["remote"])
        let section = try #require(json["remote"] as? [String: Any])
        #expect(section["enabled"] as? Bool == true)
        #expect(section["bind"] as? [String] == ["127.0.0.1", "::1"])
        #expect(section["port"] as? Int == 8123)
        #expect(section["invitationOnly"] as? Bool == true)
        #expect(try mode(file) == 0o600)
    }

    @Test func keepsUnknownAndUnrelatedKeysFromJSON5() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        let text = """
        {
          // a comment
          "foo": 1,
          /* block */
          "claude": { "settings": "~/x.json" },
          "remote": { "port": 1111, "future": "keep", "enabled": false },
        }
        """
        try Data(text.utf8).write(to: file)
        try RemoteConfigWriter(file: file).write(remote)
        let json = try object(file)
        #expect(json["foo"] as? Int == 1)
        #expect((json["claude"] as? [String: Any])?["settings"] as? String == "~/x.json")
        let section = try #require(json["remote"] as? [String: Any])
        #expect(section["port"] as? Int == 8123)
        #expect(section["enabled"] as? Bool == true)
        #expect(section["future"] as? String == "keep")
        #expect(try mode(file) == 0o600)
        let raw = try String(contentsOf: file, encoding: .utf8)
        #expect(raw.components(separatedBy: "\"port\"").count == 2)
    }

    @Test func tightensALooseExistingMode() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        try Data("{}".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try RemoteConfigWriter(file: file).write(remote)
        #expect(try mode(file) == 0o600)
    }

    @Test func unparseableFileIsLeftUntouched() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        let bytes = Data("{ nope".utf8)
        try bytes.write(to: file)
        do {
            try RemoteConfigWriter(file: file).write(remote)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message.hasPrefix("config.json can't be read"))
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func nonObjectTopLevelIsRefused() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        let bytes = Data("[1, 2]".utf8)
        try bytes.write(to: file)
        #expect(throws: ProtocolError.self) { try RemoteConfigWriter(file: file).write(remote) }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func roundTripsThroughConfigLoader() throws {
        let temp = try TempDir()
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        try RemoteConfigWriter(file: paths.configFile).write(remote)
        let loaded = ConfigLoader(paths: paths).load(repositoryRoot: nil)
        #expect(loaded.issues.isEmpty)
        #expect(loaded.config.remote == remote)
    }

    @Test func nonFiniteNumbersAreRefusedWithoutCrashing() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        let bytes = Data("{\"x\": NaN}".utf8)
        try bytes.write(to: file)
        do {
            try RemoteConfigWriter(file: file).write(remote)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message == "config.json has values that can't be written as JSON")
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func unreadableConfigIsNotTreatedAsMissing() throws {
        let temp = try TempDir()
        let directory = temp.url.appending(path: "config.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            try RemoteConfigWriter(file: directory).write(remote)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message.hasPrefix("config.json can't be read"))
        }
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) && isDirectory.boolValue)

        let file = temp.url.appending(path: "locked.json")
        let bytes = Data("{\"foo\": 1}".utf8)
        try bytes.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
        if geteuid() != 0 {
            #expect(throws: ProtocolError.self) { try RemoteConfigWriter(file: file).write(remote) }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }

    @Test func nonObjectRemoteSectionIsRefused() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "config.json")
        let bytes = Data("{\"remote\": true}".utf8)
        try bytes.write(to: file)
        do {
            try RemoteConfigWriter(file: file).write(remote)
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
            #expect(error.message == "remote in config.json is not an object")
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func createsTheParentDirectoryPrivate() throws {
        let temp = try TempDir()
        let file = temp.url.appending(path: "fresh/config.json")
        try RemoteConfigWriter(file: file).write(remote)
        #expect(try mode(file.deletingLastPathComponent()) == 0o700)
    }
}
