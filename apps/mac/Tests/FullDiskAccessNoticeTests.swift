import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct FullDiskAccessNoticeTests {
    @Test func saysNothingWhenGranted() {
        #expect(FullDiskAccessNotice.make(fullDiskAccess: true, isConnected: true, hostName: "Studio", appName: "Percolator") == nil)
    }

    @Test func saysNothingWhenUnknown() {
        #expect(FullDiskAccessNotice.make(fullDiskAccess: nil, isConnected: true, hostName: "Studio", appName: "Percolator") == nil)
    }

    @Test func saysNothingWhenNotConnected() {
        #expect(FullDiskAccessNotice.make(fullDiskAccess: false, isConnected: false, hostName: "Studio", appName: "Percolator") == nil)
    }

    @Test func namesTheHostAndTheAppWhenMissing() throws {
        let notice = try #require(FullDiskAccessNotice.make(
            fullDiskAccess: false, isConnected: true, hostName: "Studio", appName: "Percolator Dev"
        ))
        #expect(notice.title == "Percolator can't read protected folders")
        #expect(notice.steps.contains("Studio"))
        #expect(notice.steps.contains("Percolator Dev"))
        #expect(notice.steps.contains("Full Disk Access"))
        #expect(notice.steps.contains("+"))
    }

    @Test func theWordingFitsThisMacAndRemotes() throws {
        for host in ["this Mac", "Studio"] {
            let notice = try #require(FullDiskAccessNotice.make(
                fullDiskAccess: false, isConnected: true, hostName: host, appName: "Percolator"
            ))
            #expect(notice.steps.contains("On \(host),"))
            #expect(!notice.steps.contains("that Mac"))
        }
    }

    @Test func theRowWarningNamesTheHost() throws {
        let notice = try #require(FullDiskAccessNotice.make(
            fullDiskAccess: false, isConnected: true, hostName: "Studio", appName: "Percolator"
        ))
        #expect(notice.rowWarning.contains("Studio"))
        #expect(notice.rowWarning.hasPrefix("No Full Disk Access"))
        #expect(notice.rowWarning.contains("Percolator"))
        #expect(notice.rowWarning.contains("+"))
    }

    @Test func theSettingsLinkIsThePrivacyPane() {
        #expect(FullDiskAccessNotice.settingsURL.absoluteString.hasSuffix("Privacy_AllFiles"))
    }

    @Test func thisAppNameIsNeverEmpty() {
        #expect(!FullDiskAccessNotice.thisAppName.isEmpty)
    }
}
