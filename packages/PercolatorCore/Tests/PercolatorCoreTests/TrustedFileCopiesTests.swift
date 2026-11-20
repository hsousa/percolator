import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `TrustedFileCopies` reads only what it wrote: a damaged, foreign or hostile record never shows as the approved version.
@Suite(.timeLimit(.minutes(1))) struct TrustedFileCopiesTests {
    static let file = ".mcp.json"
    static let text = #"{"mcpServers": {}}"#
    static let hash = "approved-hash"

    struct Fixture {
        let temp: TempDir
        let copies: TrustedFileCopies

        init() throws {
            temp = try TempDir()
            copies = TrustedFileCopies(projectDirectory: temp.url)
        }

        var manifest: URL { copies.directory.appending(path: "approved.json") }

        func recordText() throws {
            let data = Data(TrustedFileCopiesTests.text.utf8)
            let item = TrustItem(file: TrustedFileCopiesTests.file, key: TrustItem.contentsKey, value: ClaudeProjectFiles.hashValue(of: data))
            try copies.record(items: [item], contents: [TrustedFileCopiesTests.file: data], trustHash: TrustedFileCopiesTests.hash)
        }

        func writeManifest(_ json: String) throws {
            try FileManager.default.createDirectory(at: copies.directory, withIntermediateDirectories: true)
            try json.write(to: manifest, atomically: true, encoding: .utf8)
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

    @Test func aMalformedOrNewerManifestMeansUnknown() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        for json in ["not json", #"{"version": 2, "files": []}"#, #"{"files": 3}"#, "[]"] {
            try f.writeManifest(json)
            #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
        }
    }

    @Test func anOversizedManifestIsNotRead() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let padding = String(repeating: " ", count: TrustedFileCopies.maxManifestBytes)
        try f.writeManifest(#"{"version": 1, "files": []}"# + padding)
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
        try f.writeManifest(#"{"version": 1, "trustHash": "approved-hash", "files": [{"file": ".mcp.json", "value": "sha256:../../etc/passwd (3 bytes)", "kept": true}]}"#)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash)?.text == nil)
    }

    @Test func anUnhashedApprovalExplainsWhy() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let item = TrustItem(file: Self.file, key: TrustItem.contentsKey, value: ClaudeProjectFiles.notRegular)
        try f.copies.record(items: [item], contents: [:], trustHash: Self.hash)
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == TrustFileVersion(exists: true, unshownReason: ClaudeProjectFiles.unshownReason(for: ClaudeProjectFiles.notRegular)))
    }

    @Test func clearRemovesEverything() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.recordText()
        try f.copies.clear()
        #expect(!FileManager.default.fileExists(atPath: f.copies.directory.path))
        #expect(f.copies.approved(Self.file, trustHash: Self.hash) == nil)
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
    }
}
