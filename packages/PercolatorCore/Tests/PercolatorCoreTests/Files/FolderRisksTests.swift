import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Which folders are warned about before they become a project (#544).
@Suite(.timeLimit(.minutes(1))) struct FolderRisksTests {
    private static let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)

    @Test(arguments: [
        ("/", FolderRisk.aboveHome), ("/Users", .aboveHome), ("/users/", .aboveHome), ("/Users/me/..", .aboveHome),
        ("/Users/me", .home), ("/Users/me/", .home), ("/users/ME", .home), ("/Users/me/code/..", .home),
        ("/Users/me/code", nil), ("/Users/me/Downloads", nil), ("/Users/me/Library", nil), ("/Users/me2", nil), ("/Users/other", nil),
        ("/System", .aboveHome), ("/System/Volumes/Data", .aboveHome), ("/System/Volumes/Data/Users", .aboveHome),
        ("/System/Volumes/Data/Users/me", .home), ("/System/Volumes/Data/Users/me/code", nil),
        ("/System/Volumes/Data/Users/me/Library/Mobile Documents/x", .iCloud), ("/System/Library", nil),
        ("/Volumes/USB", nil), ("/tmp", nil),
        ("/Users/me/Library/Mobile Documents", .iCloud), ("/Users/me/Library/Mobile Documents/x", .iCloud),
        ("/Users/me/library/mobile documents/com~apple~CloudDocs/app", .iCloud), ("/Users/other/Library/Mobile Documents/x", nil),
    ] as [(String, FolderRisk?)])
    func classifies(path: String, risk: FolderRisk?) {
        for synced: Set<String> in [[], ["Desktop", "Documents"]] {
            #expect(FolderRisks(home: Self.home, syncedHomeFolders: synced).risk(of: path) == risk)
        }
    }

    @Test(arguments: ["Desktop", "Documents", "desktop/app", "Documents/Code/app"])
    func desktopAndDocumentsOnlyWhenTheySync(path: String) {
        let path = "/Users/me/" + path
        #expect(FolderRisks(home: Self.home, syncedHomeFolders: ["Desktop", "Documents"]).risk(of: path) == .iCloud)
        #expect(FolderRisks(home: Self.home, syncedHomeFolders: []).risk(of: path) == nil)
        #expect(FolderRisks(home: Self.home, syncedHomeFolders: ["Desktop"]).risk(of: path) == (path.lowercased().contains("desktop") ? .iCloud : nil))
    }

    /// A project goes in a folder of its own, so home is a fine place for one.
    @Test func whereAProjectIsPutOnlySyncingMatters() {
        let risks = FolderRisks(home: Self.home, syncedHomeFolders: [])
        #expect(risks.risk(ofProjectIn: "/Users/me") == nil)
        #expect(risks.risk(ofProjectIn: "/") == nil)
        #expect(risks.risk(ofProjectIn: "/Users/me/Library/Mobile Documents/x") == .iCloud)
    }

    @Test func aLinkedHomeCountsUnderBothItsPaths() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let real = temp.url.appending(path: "disk/me"), link = temp.url.appending(path: "me")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let risks = FolderRisks(home: link, syncedHomeFolders: [])
        #expect(risks.risk(of: link.path) == .home && risks.risk(of: real.path) == .home)
        #expect(risks.risk(of: real.deletingLastPathComponent().path) == .aboveHome)
        #expect(risks.risk(of: real.path + "/Library/Mobile Documents/x") == .iCloud)
    }

    @Test func findersPreferenceSaysWhatSyncs() {
        func synced(_ values: [String: Any]) -> Set<String> { FolderRisks.syncedHomeFolders { values[$0] } }
        #expect(synced(["FXICloudDriveDesktop": 1, "FXICloudDriveDocuments": true]) == ["Desktop", "Documents"])
        #expect(synced(["FXICloudDriveDesktop": 0, "FXICloudDriveDocuments": 1]) == ["Documents"])
        #expect(synced([:]).isEmpty && synced(["FXICloudDriveDesktop": "odd"]).isEmpty)
    }
}
