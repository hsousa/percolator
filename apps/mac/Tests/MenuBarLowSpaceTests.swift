import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #806: the helper's low-space row follows the daemon's live list; each `disk.lowSpace` report becomes a notification.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MenuBarLowSpaceTests {
    final class Posted {
        var notices: [LowSpacePresentation.Notice] = []
        var retracted: [[String]] = []
    }

    private func connected(_ posted: Posted) async -> (MenuBarHelperModel, ShutdownLink) {
        let link = ShutdownLink()
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: ShutdownConnector(link: link), backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: { _ in }, parentPID: { 501 },
                sleep: ManualSleep().sleeper, notify: { posted.notices.append($0) },
                retract: { posted.retracted.append($0) })
        )
        model.start()
        _ = await HostScopeFixtures.eventually { model.isConnected }
        return (model, link)
    }

    @Test func theRowShowsWhileAVolumeIsLowAndGoesWhenNoneIs() async {
        let (model, link) = await connected(Posted())
        #expect(model.lowSpaceLine == nil)
        let low = DiskLowVolume(volumePath: "/", freeBytes: 12_000_000_000, thresholdBytes: 50_000_000_000)
        link.send(.diskLowSpaceState(DiskLowSpaceState(volumes: [low])))
        #expect(await HostScopeFixtures.eventually { model.lowSpaceLine != nil })
        #expect(model.lowSpaceLine == LowSpacePresentation.menuLine(for: [low]))
        #expect(model.lowSpaceLabel == LowSpacePresentation.accessibilityLabel(for: [low]))
        link.send(.diskLowSpaceState(DiskLowSpaceState(volumes: [])))
        #expect(await HostScopeFixtures.eventually { model.lowSpaceLine == nil })
        await model.store.stop()
    }

    @Test func theRowHidesWhileNotConnected() async {
        let (model, link) = await connected(Posted())
        link.send(.diskLowSpaceState(DiskLowSpaceState(volumes: [DiskLowVolume(volumePath: "/", freeBytes: 1, thresholdBytes: 2)])))
        #expect(await HostScopeFixtures.eventually { model.lowSpaceLine != nil })
        link.drop()
        #expect(await HostScopeFixtures.eventually { !model.isConnected })
        #expect(model.lowSpaceLine == nil, "a list from a lost daemon is stale")
        await model.store.stop()
    }

    @Test func eachReportPostsItsNotice() async {
        let posted = Posted()
        let (model, link) = await connected(posted)
        let report = DiskLowSpace(
            volumePath: "/", freeBytes: 40_000_000_000, thresholdBytes: 50_000_000_000, freedBytes: 0, trashedSlots: 0, stillLow: true
        )
        link.send(.diskLowSpace(report))
        #expect(await HostScopeFixtures.eventually { posted.notices.count == 1 })
        #expect(posted.notices == [LowSpacePresentation.notice(for: report)])
        await model.store.stop()
    }

    @Test func aVolumeAboveAgainHasItsNoticeTakenBack() async {
        let posted = Posted()
        let (model, link) = await connected(posted)
        let root = DiskLowVolume(volumePath: "/", freeBytes: 1, thresholdBytes: 2)
        let build = DiskLowVolume(volumePath: "/Volumes/Build", freeBytes: 1, thresholdBytes: 2)
        link.send(.diskLowSpaceState(DiskLowSpaceState(volumes: [root, build])))
        #expect(await HostScopeFixtures.eventually { model.lowSpaceHandled.count == 2 })
        link.send(.diskLowSpaceState(DiskLowSpaceState(volumes: [root])))
        #expect(await HostScopeFixtures.eventually { posted.retracted == [["disk-low|/Volumes/Build"]] })
        await model.store.stop()
    }
}
