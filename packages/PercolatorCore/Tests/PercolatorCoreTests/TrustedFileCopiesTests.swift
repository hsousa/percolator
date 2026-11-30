import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// `TrustedFileCopies` reads only what it wrote: a damaged, foreign or hostile record never shows as the approved version.
@Suite(.timeLimit(.minutes(1))) struct TrustedFileCopiesTests {
    static let file = ".mcp.json"
    static let text = #"{"mcpServers": {}}"#
    static let hash = "approved-hash"
    static let project = ProjectID(host: HostID(rawValue: "test"), local: "p1")

    struct Fixture {
        let temp: TempDir
        let database: DaemonDatabase
        let copies: TrustedFileCopies

        init() throws {
            temp = try TempDir()
            database = try testDatabase(in: temp.url)
            copies = TrustedFileCopies(project: TrustedFileCopiesTests.project, projectDirectory: temp.url, database: database)
        }

        func manifests() throws -> [String: String] { try storedRows(database, .trustedFiles) }

        func recordText() throws {
            let data = Data(TrustedFileCopiesTests.text.utf8)
            let item = TrustItem(file: TrustedFileCopiesTests.file, key: TrustItem.contentsKey, value: ClaudeProjectFiles.hashValue(of: data))
            try copies.record(items: [item], contents: [TrustedFileCopiesTests.file: data], trustHash: TrustedFileCopiesTests.hash)
        }

        func writeManifest(_ json: String) throws {
            try seedRow(database, .trustedFiles, id: TrustedFileCopiesTests.project.local, json)
        }
    }

    @Test func aRecordedCopyReadsBack() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == TrustFileVersion(exists: true, text: Self.text))
        #expect(f.copies.approved(".claude/settings.json", trustHash: Self.hash) == .absent)
    }

    @Test func noRecordMeansUnknown() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
        try f.copies.clear()
    }

    @Test func aMalformedManifestMeansUnknown() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        for json in ["not json", "{}", #"{"files": 3}"#, "[]"] {
            try f.writeManifest(json)
            #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
        }
    }

    @Test func anOversizedManifestIsNotRead() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let manifest = #"{"trustHash": "approved-hash", "files": []}"#
        try f.writeManifest(manifest)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == .absent)
        try f.writeManifest(manifest + String(repeating: " ", count: TrustedFileCopies.maxManifestBytes))
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
    }

    @Test func aTamperedCopyIsNotShownAsApproved() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        let copy = f.copies.directory.appending(path: ClaudeProjectFiles.hex(of: Data(Self.text.utf8)))
        try "evil".write(to: copy, atomically: true, encoding: .utf8)
        let approved = try #require(f.copies.approved(Self.file, trustHash: Self.hash))
        #expect(approved.exists && approved.text == nil && approved.unshownReason != nil)
    }

    @Test func aCopyReplacedByALinkIsNotReadThrough() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        let copy = f.copies.directory.appending(path: ClaudeProjectFiles.hex(of: Data(Self.text.utf8)))
        let elsewhere = f.temp.url.appending(path: "elsewhere")
        try Self.text.write(to: elsewhere, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.createSymbolicLink(at: copy, withDestinationURL: elsewhere)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash)?.text == nil)
    }

    @Test func aManifestNamingAPathOutsideTheFolderReadsNothing() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.writeManifest(#"{"trustHash": "approved-hash", "files": [{"file": ".mcp.json", "value": "sha256:../../etc/passwd (3 bytes)", "kept": true}]}"#)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash)?.text == nil)
    }

    @Test func anUnhashedApprovalExplainsWhy() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let item = TrustItem(file: Self.file, key: TrustItem.contentsKey, value: ClaudeProjectFiles.notRegular)
        try f.copies.record(items: [item], contents: [:], trustHash: Self.hash)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == TrustFileVersion(exists: true, unshownReason: ClaudeProjectFiles.unshownReason(for: ClaudeProjectFiles.notRegular)))
    }

    @Test func clearRemovesTheDirectoryAndTheRow() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        try seedRow(f.database, .trustedFiles, id: "other", "{}")
        #expect(try f.manifests().keys.sorted() == ["other", Self.project.local])
        try f.copies.clear()
        #expect(!FileManager.default.fileExists(atPath: f.copies.directory.path))
        #expect(try f.manifests().keys.sorted() == ["other"])
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
    }

    @Test func aClearThatCantDeleteTheRowThrowsButRemovesTheCopies() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        try f.database.blockWrites(to: .trustedFiles)
        #expect(throws: (any Error).self) { try f.copies.clear() }
        #expect(!FileManager.default.fileExists(atPath: f.copies.directory.path))
    }

    @Test func withoutADatabaseRecordingThrowsAndNothingIsApproved() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let copies = TrustedFileCopies(project: Self.project, projectDirectory: temp.url, database: nil)
        #expect(throws: ProtocolError.self) { try copies.record(items: [], contents: [:], trustHash: Self.hash) }
        #expect(copies.approved(Self.file, trustHash: Self.hash) == nil)
        try copies.clear()
        #expect(!FileManager.default.fileExists(atPath: copies.directory.path))
    }

    @Test func aRecordForAnotherHashIsUnknown() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        #expect(f.copies.approved(Self.file, trustHash: "other") == nil)
        #expect(f.copies.approved(Self.file, trustHash: nil) == nil)
    }

    @Test func rebindMovesOnlyTheRecordOfTheOldHash() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        try f.copies.rebind(from: "other", to: "new")
        #expect(f.copies.approved(Self.file, trustHash: Self.hash)?.text == Self.text)
        try f.copies.rebind(from: Self.hash, to: "new")
        #expect(f.copies.approved(Self.file, trustHash: "new")?.text == Self.text)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
    }

    @Test func rebindWithoutARecordDoesNothing() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.copies.rebind(from: nil, to: "new")
        #expect(!FileManager.default.fileExists(atPath: f.copies.directory.path))
        #expect(try f.manifests().isEmpty)
    }
}
