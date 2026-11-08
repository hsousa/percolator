import PercolatorClient
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct AccountsPaneModelTests {
    typealias F = HostScopeFixtures

    @Test func removalOnThisMacSaysThisMac() {
        #expect(AccountsPaneModel.removeMessage(label: "Work", hostName: "This Mac", isLocal: true)
            == "Work's account folder is deleted from This Mac.")
    }

    @Test func removalOnARemoteNamesTheHost() {
        #expect(AccountsPaneModel.removeMessage(label: "Work", hostName: "Studio", isLocal: false)
            == "Work's account folder is deleted from Studio.")
    }

    @Test func aBlankRemoteNameFallsBackToThatHost() {
        #expect(AccountsPaneModel.removeMessage(label: "Work", hostName: " ", isLocal: false)
            == "Work's account folder is deleted from that host.")
    }

    @Test func readOnlyDisablesEveryEdit() {
        #expect(AccountsPaneModel.canEdit(readOnly: false))
        #expect(!AccountsPaneModel.canEdit(readOnly: true))
    }

    @Test func theRemoteScopeUsesItsOwnStoreNotThisMacsAndNamesItInTheCopy() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts)
        let scope = try #require(app.scope(for: studio.ref))
        #expect(scope.store !== app.local.store)
        #expect(AccountsPaneModel.removeMessage(label: "A", scope: scope).hasSuffix("Studio."))
        #expect(AccountsPaneModel.removeMessage(label: "A", scope: app.local).hasSuffix("This Mac."))
    }
}
