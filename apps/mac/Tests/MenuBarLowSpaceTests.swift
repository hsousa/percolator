import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #806: the helper's low-space row follows the daemon's live list; each `disk.lowSpace` report becomes a notification.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MenuBarLowSpaceTests {
    final class Posted {
        var notices: [HelperNotice] = []
        var retracted: [[String]] = []
    }

    private func connected(_ posted: Posted) async -> (MenuBarHelperModel, ShutdownLink) {
        let link = ShutdownLink()
        let model = MenuBarHelperModel(
            store: DaemonStore(connector: ShutdownConnector(link: link), backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))),
            effects: MenuBarHelperModel.Effects(
                confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: {}, parentPID: { 501 },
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

/// #1573: a busy simulator's report becomes a notification, taken back once the queue shows it calm or gone.
@MainActor @Suite(.timeLimit(.minutes(1))) struct MenuBarHighCPUTests {
    /// A connected helper over a fake queue; `saved` outlives it, as its defaults do.
    @MainActor private final class Helper {
        let posted = MenuBarLowSpaceTests.Posted()
        let link = ShutdownLink()
        let source = FakeSlotSource()
        var saved: [String: Date]
        private(set) var model: MenuBarHelperModel!

        init(saved: [String: Date] = [:]) async {
            self.saved = saved
            model = MenuBarHelperModel(
                store: DaemonStore(connector: ShutdownConnector(link: link), backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))),
                effects: MenuBarHelperModel.Effects(
                    confirm: { _ in .whenIdle }, showFailure: { _ in }, terminate: {}, parentPID: { 501 },
                    sleep: ManualSleep().sleeper, notify: { [posted] in posted.notices.append($0) },
                    retract: { [posted] in posted.retracted.append($0) },
                    loadEpisodes: { saved }, saveEpisodes: { [weak self] in self?.saved = $0 }),
                slots: SlotQueue(source: { [source] in source }))
            model.start()
            #expect(await HostScopeFixtures.eventually { self.model.isConnected })
        }

        func push(_ revision: UInt64, _ simulators: [BootedSimulator]?) {
            source.push(SlotSnapshot(revision: revision, pools: [], jobs: [], simulators: simulators))
        }
    }

    private static let start = Date(timeIntervalSince1970: 0)

    private static func simulator(since: Date? = start) -> BootedSimulator {
        BootedSimulator(udid: "U", name: "Lab iPad", outside: true, reason: .outside, cpuPercent: 1_400, highCPUSince: since)
    }

    @Test func aReportNamesItsSimulatorAndIsTakenBackOnceCalm() async {
        let helper = await Helper()
        let report = SimulatorHighCPU(simulator: Self.simulator(), cores: 18)
        helper.link.send(.simulatorHighCPU(report))
        #expect(await HostScopeFixtures.eventually { helper.posted.notices.count == 1 })
        #expect(helper.posted.notices == [SimulatorHighCPUPresentation.notice(for: report, session: nil)])

        helper.push(1, [Self.simulator()])
        #expect(await HostScopeFixtures.eventually { helper.model.slots.shown.simulators != nil && helper.model.highCPUHandled == ["U"] })
        #expect(helper.posted.retracted.isEmpty)
        helper.push(2, [Self.simulator(since: nil)])
        #expect(await HostScopeFixtures.eventually { helper.posted.retracted == [["sim-cpu|U"]] })
        #expect(helper.posted.notices.count == 1, "the queue showing it is no second notice")
        #expect(helper.saved.isEmpty)
        await helper.model.store.stop()
    }

    /// The report is one-shot: a helper that wasn't connected learns of the episode from the queue.
    @Test func anEpisodeWhoseReportWasMissedIsStillAnnouncedOnce() async {
        let helper = await Helper()
        helper.push(1, [Self.simulator()])
        #expect(await HostScopeFixtures.eventually { helper.posted.notices.map(\.identifier) == ["sim-cpu|U"] })
        helper.link.send(.simulatorHighCPU(SimulatorHighCPU(simulator: Self.simulator(), cores: 18)))
        helper.link.send(.simulatorHighCPU(SimulatorHighCPU(simulator: Self.simulator(since: Date(timeIntervalSince1970: 900)), cores: 18)))
        #expect(await HostScopeFixtures.eventually { helper.posted.notices.count == 2 })
        #expect(helper.saved == ["U": Date(timeIntervalSince1970: 900)], "the same episode's report posted nothing")
        await helper.model.store.stop()
    }

    @Test func aRelaunchedHelperTakesBackAnEarlierOnesNotice() async {
        let helper = await Helper(saved: ["U": Self.start])
        helper.push(1, [])
        #expect(await HostScopeFixtures.eventually { helper.posted.retracted == [["sim-cpu|U"]] })
        #expect(helper.saved.isEmpty)
        await helper.model.store.stop()
    }

    @Test func aRelaunchedHelperDoesNotAnnounceTheSameEpisodeAgain() async {
        let helper = await Helper(saved: ["U": Self.start])
        var other = Self.simulator()
        other.udid = "V"
        helper.push(1, [Self.simulator(), other])
        #expect(await HostScopeFixtures.eventually { !helper.posted.notices.isEmpty })
        #expect(helper.posted.notices.map(\.identifier) == ["sim-cpu|V"])
        #expect(helper.posted.retracted.isEmpty)
        await helper.model.store.stop()
    }
}

/// A notice waiting on macOS's permission question (#1573).
@MainActor @Suite(.timeLimit(.minutes(1))) struct HelperNoticeOutboxTests {
    @MainActor private final class Fake {
        var answer: CheckedContinuation<Bool, Never>?
        var adding: CheckedContinuation<Void, Never>?
        var holdsAdd = false
        var added: [HelperNotice] = []
        var removed: [[String]] = []
    }

    private func outbox(_ fake: Fake) -> HelperNoticeOutbox {
        HelperNoticeOutbox(center: HelperNoticeOutbox.Center(
            authorize: { await withCheckedContinuation { fake.answer = $0 } },
            add: { notice in
                if fake.holdsAdd { await withCheckedContinuation { fake.adding = $0 } }
                fake.added.append(notice)
            },
            remove: { fake.removed.append($0) }, failed: { _ in }))
    }

    private let notice = SimulatorHighCPUPresentation.notice(
        for: SimulatorHighCPU(simulator: BootedSimulator(udid: "U", name: "Lab iPad", outside: true, reason: .outside), cores: 18), session: nil)

    @Test func anAllowedNoticeIsPostedAndADeniedOneIsNot() async {
        for allowed in [true, false] {
            let fake = Fake()
            let outbox = outbox(fake)
            let post = Task { await outbox.post(notice) }
            #expect(await HostScopeFixtures.eventually { fake.answer != nil })
            fake.answer?.resume(returning: allowed)
            await post.value
            #expect(fake.added == (allowed ? [notice] : []))
            #expect(fake.removed.isEmpty)
        }
    }

    @Test func oneTakenBackWhileMacOSAsksNeverAppears() async {
        let fake = Fake()
        let outbox = outbox(fake)
        let post = Task { await outbox.post(notice) }
        #expect(await HostScopeFixtures.eventually { fake.answer != nil })
        outbox.retract([notice.identifier])
        fake.answer?.resume(returning: true)
        await post.value
        #expect(fake.added.isEmpty)
    }

    @Test func oneTakenBackWhileItIsHandedOverIsRemovedAgain() async {
        let fake = Fake()
        fake.holdsAdd = true
        let outbox = outbox(fake)
        let post = Task { await outbox.post(notice) }
        #expect(await HostScopeFixtures.eventually { fake.answer != nil })
        fake.answer?.resume(returning: true)
        #expect(await HostScopeFixtures.eventually { fake.adding != nil })
        outbox.retract([notice.identifier])
        fake.adding?.resume()
        await post.value
        #expect(fake.removed == [[notice.identifier], [notice.identifier]])
    }
}
