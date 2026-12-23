import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SlotSimulatorPresentationTests {
    static let now = Date(timeIntervalSince1970: 1_000_000)

    static func sim(
        _ udid: String, _ reason: BootedSimulatorReason, name: String = "iPhone 17 Pro", outside: Bool = false,
        checkout: String? = "ptr-03", usedAgo: Double? = nil, keptFor: Double? = nil, footprint: UInt64? = 2_400_000_000
    ) -> BootedSimulator {
        BootedSimulator(
            udid: udid, name: name, checkout: outside ? nil : checkout, outside: outside, reason: reason,
            lastUsedAt: usedAgo.map { now.addingTimeInterval(-$0) }, keptUntil: keptFor.map { now.addingTimeInterval($0) },
            footprintBytes: footprint)
    }

    static let owner = SlotSimulatorOwner(
        project: "game-prototype", session: "Level editor",
        tile: SlotProjectTile(project: nil, name: "game-prototype", icon: .default, tint: nil))

    @Test(arguments: [
        ("My Phone", "iPhone 17 Pro", "iOS 27.0", "iphone"),
        ("Tablet", "iPad Pro 13-inch (M5)", "iOS 27.0", "ipad"),
        ("Wrist", "Apple Watch Ultra 3", nil, "applewatch"),
        ("Unknown kind", nil, "watchOS 13.0", "applewatch"),
        ("Living room", "Apple TV 4K", "tvOS 27.0", "appletv"),
        ("Headset", nil, "visionOS 27.0", "visionpro"),
        ("iPad Air", nil, nil, "ipad"),
        ("Mystery", nil, nil, "iphone"),
    ] as [(String, String?, String?, String)])
    func theRowGlyphIsTheDeviceKind(_ name: String, _ type: String?, _ runtime: String?, _ symbol: String) {
        let simulator = BootedSimulator(udid: "u", name: name, deviceType: type, runtime: runtime, outside: false, reason: .idle)
        #expect(SlotSimulatorPresentation(simulator, owner: nil, now: Self.now).symbol == symbol)
        #expect(SlotSimulatorDevice.symbol(simulator) == symbol)
    }

    @Test func ordersInUseThenKeptThenIdleByLastUseThenOutside() {
        let sims = [
            Self.sim("out", .outside, outside: true), Self.sim("idle-old", .idle, usedAgo: 900), Self.sim("kept", .kept),
            Self.sim("held", .held), Self.sim("idle-new", .idle, usedAgo: 60), Self.sim("agent", .agent), Self.sim("test", .test),
            Self.sim("unknown", .unknown), Self.sim("live", .live),
        ]
        #expect(SlotSimulatorList.ordered(sims).map(\.udid) == [
            "live", "test", "agent", "held", "unknown", "kept", "idle-new", "idle-old", "out",
        ])
    }

    @Test func tiesOrderByNameThenUDID() {
        let sims = [Self.sim("B", .live, name: "iPad"), Self.sim("A", .live, name: "iPhone"), Self.sim("A2", .live, name: "iPad")]
        #expect(SlotSimulatorList.ordered(sims).map(\.udid) == ["A2", "B", "A"])
    }

    @Test(arguments: [
        (BootedSimulatorReason.live, "Live", SlotSimulatorChip.Tint.green),
        (.test, "Test", .blue), (.agent, "Agent", .green), (.held, "Held", .blue), (.outside, "Outside", .orange),
        (.kept, "Kept", .purple), (.idle, "Idle", .gray),
    ])
    func eachReasonHasItsChip(reason: BootedSimulatorReason, text: String, tint: SlotSimulatorChip.Tint) throws {
        let chip = try #require(SlotSimulatorChip(Self.sim("u", reason), now: Self.now))
        #expect(chip.text == text)
        #expect(chip.tint == tint)
    }

    @Test func keptAndIdleCountMinutes() {
        func text(_ sim: BootedSimulator) -> String? { SlotSimulatorChip(sim, now: Self.now)?.text }
        #expect(text(Self.sim("u", .kept, keptFor: 1_430)) == "Kept 24 min")
        #expect(text(Self.sim("u", .kept, keptFor: -5)) == "Kept 1 min")
        #expect(text(Self.sim("u", .idle, usedAgo: 570)) == "Idle 9 min")
        #expect(text(Self.sim("u", .idle, usedAgo: 20)) == "Idle <1 min")
        #expect(SlotSimulatorChip(Self.sim("u", .unknown), now: Self.now) == nil)
    }

    @Test func theMeterShowsTheCapAndThePartOverIt() {
        let six = (0..<6).map { Self.sim("\($0)", .idle, footprint: $0 == 0 ? 2_600_000_000 : 2_300_000_000) }
        let over = SlotSimulatorMeter(simulators: six, cap: 4)
        #expect(over.text == "6/4 · 14.1 GB")
        #expect(over.isOverCap)
        #expect(abs(over.within - 4.0 / 6) < 0.001 && abs(over.over - 2.0 / 6) < 0.001)
        let under = SlotSimulatorMeter(simulators: Array(six.prefix(2)), cap: 4)
        #expect(under.text == "2/4 · 4.9 GB")
        #expect(!under.isOverCap && under.within == 0.5)
        let off = SlotSimulatorMeter(simulators: six, cap: nil)
        #expect(off.text == "6 · 14.1 GB")
        #expect(!off.isOverCap && off.within == 0)
        #expect(off.accessibilityLabel == "Simulators, 6 booted, 14.1 GB")
    }

    @Test func largeFiguresAndUnsampledOnes() {
        let meter = SlotSimulatorMeter(
            simulators: [Self.sim("a", .live, footprint: 10_200_000_000), Self.sim("b", .live, footprint: nil)], cap: 4)
        #expect(meter.text == "2/4 · 10.2 GB")
        let row = SlotSimulatorPresentation(Self.sim("b", .live, footprint: nil), owner: nil, now: Self.now)
        #expect(row.memory == nil && row.compactSubtitle == "ptr-03")
    }

    @Test func subtitlesNameTheSessionElseTheCheckoutElseOutside() {
        let owned = SlotSimulatorPresentation(Self.sim("u", .live), owner: Self.owner, now: Self.now)
        #expect(owned.project == "game-prototype")
        #expect(owned.subtitle == "Level editor")
        #expect(owned.compactSubtitle == "Level editor · 2.4 GB")
        #expect(owned.accessibilityLabel == "iPhone 17 Pro, game-prototype · Level editor, Live, 2.4 GB")
        let orphan = SlotSimulatorPresentation(Self.sim("u", .idle), owner: nil, now: Self.now)
        #expect(orphan.project == nil && orphan.subtitle == "ptr-03")
        let outside = SlotSimulatorPresentation(Self.sim("u", .outside, outside: true), owner: Self.owner, now: Self.now)
        #expect(outside.project == nil && outside.subtitle == "outside Percolator")
        #expect(outside.compactSubtitle == "outside Percolator · 2.4 GB")
    }

    @Test func theOwnerIsTheSessionsProjectNeverForAnOutsideOne() {
        let host = HostID(rawValue: "h")
        let project = Project(
            id: ProjectID(host: host, local: "p"), name: "snout", path: "/src/snout", isGitRepository: true,
            settings: ProjectSettings(resolvedIcon: .image(path: "logo.png", token: "t1")))
        let session = Session(
            id: SessionID(host: host, local: "s"), projectID: project.id, name: "Hinge layout", workspace: .root, status: .idle,
            agents: [], createdAt: Self.now, lastActivityAt: Self.now)
        let data = Data([1])
        let owner = SlotSimulatorOwner.resolve(
            Self.sim("u", .live), session: session, projects: [project], imageData: { $1 == "t1" ? data : nil })
        #expect(owner?.project == "snout" && owner?.session == "Hinge layout")
        #expect(owner?.tile.image == ProjectTileImage(project: project.id, data: data))
        #expect(SlotSimulatorOwner.resolve(Self.sim("u", .outside, outside: true), session: session, projects: [project]) == nil)
        #expect(SlotSimulatorOwner.resolve(Self.sim("u", .live), session: nil, projects: [project]) == nil)
        #expect(SlotSimulatorOwner.resolve(Self.sim("u", .live), session: session, projects: []) == nil)
    }

    @Test func onlyAnIdleOwnedOneShutsDownUnasked() {
        #expect(SlotSimulatorShutdownPrompt(Self.sim("u", .idle), usedBy: "x") == nil)
        for reason: BootedSimulatorReason in [.live, .test, .agent, .held, .kept, .unknown] {
            let prompt = SlotSimulatorShutdownPrompt(Self.sim("u", reason), usedBy: "Level editor")
            #expect(prompt?.title == "iPhone 17 Pro is in use by Level editor. Shut it down anyway?", "\(reason)")
            #expect(prompt?.message == nil)
        }
        #expect(SlotSimulatorShutdownPrompt(Self.sim("u", .live), usedBy: nil)?.title
            == "iPhone 17 Pro is in use by ptr-03. Shut it down anyway?")
        #expect(SlotSimulatorShutdownPrompt(Self.sim("u", .live, checkout: nil), usedBy: nil)?.title
            == "iPhone 17 Pro is in use. Shut it down anyway?")
        let outside = SlotSimulatorShutdownPrompt(Self.sim("u", .outside, name: "iPhone 18 Pro", outside: true), usedBy: nil)
        #expect(outside?.title == "Shut down iPhone 18 Pro?")
        #expect(outside?.message == "Percolator didn't start it; Xcode or Simulator may be using it.")
    }

    @Test func sectionTitleFooterAndCounts() {
        #expect(SlotSimulatorList.sectionTitle(count: 6, cap: 4) == "Simulators · 6 of 4")
        #expect(SlotSimulatorList.sectionTitle(count: 6, cap: nil) == "Simulators · 6")
        #expect(SlotSimulatorList.footer(cap: 4) == "Idle ones shut down first when more than 4 are booted.")
        #expect(SlotSimulatorList.footer(cap: nil) == nil)
        #expect(SlotSimulatorList.footer(cap: 1) == "Idle ones shut down first when more than 1 is booted.")
        #expect(SlotSimulatorMeter(simulators: [Self.sim("a", .idle)], cap: 4, total: 6_200_000_000).text == "1/4 · 6.2 GB")
        #expect(SlotSimulatorList.countText(1) == "1 sim")
        #expect(SlotSimulatorList.countText(6) == "6 sims")
    }

    @MainActor @Test func theCardShowsAndCountsWithOnlySimulators() {
        let only = SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: [Self.sim("a", .live), Self.sim("b", .idle)])
        #expect(BuildQueueSummary.isVisible(only))
        #expect(BuildQueueSummary.text(for: only) == "Idle · 2 sims")
        let none = SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: [])
        #expect(!BuildQueueSummary.isVisible(none))
        #expect(!BuildQueueSummary.isVisible(.empty))
        #expect(BuildQueueSummary.text(for: none) == "Idle")
        let busy = SlotSnapshot(
            revision: 1, pools: [], jobs: [SlotPresentationTests.job("a", state: .running)], simulators: [Self.sim("a", .live)])
        #expect(BuildQueueSummary.text(for: busy) == "1 running · 0 waiting · 1 sim")
    }

    @MainActor @Test func theSectionIsAbsentWhenUntrackedOrNoneIsBooted() {
        func section(_ simulators: [BootedSimulator]?) -> SlotSimulatorSection? {
            SlotSimulatorSection(snapshot: SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: simulators), owner: { _ in nil })
        }
        #expect(section(nil) == nil)
        #expect(section([]) == nil)
        #expect(section([Self.sim("i", .idle), Self.sim("l", .live)])?.simulators.map(\.udid) == ["l", "i"])
    }

    @Test func olderDaemonsLoseWhatTheyDoNotKnow() {
        #expect(SlotSimulatorSupport(peerVersion: 180) == SlotSimulatorSupport(shutDown: false, keep: false))
        #expect(SlotSimulatorSupport(peerVersion: 181) == SlotSimulatorSupport(shutDown: true, keep: false))
        #expect(SlotSimulatorSupport(peerVersion: 182) == SlotSimulatorSupport())
        #expect(SlotSimulatorSupport(peerVersion: nil) == SlotSimulatorSupport(shutDown: false, keep: false))
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct SlotSimulatorActionsTests {
    private static func actions(_ source: FakeSlotSource, errors: Errors) -> SlotQueueActions {
        SlotQueueActions(slots: SlotQueue(source: { source }), onError: { errors.all.append($0) })
    }

    @MainActor final class Errors { var all: [String] = [] }

    @Test func idleGoesAtOnceInUseAsksAndKeepPinsForThirtyMinutes() async throws {
        let source = FakeSlotSource(), errors = Errors()
        let actions = Self.actions(source, errors: errors)
        await actions.requestShutDown(SlotSimulatorPresentationTests.sim("idle", .idle), usedBy: nil)
        #expect(source.shutDown == ["idle"] && actions.shuttingDown == nil)
        await actions.requestShutDown(SlotSimulatorPresentationTests.sim("live", .live), usedBy: "x")
        #expect(source.shutDown == ["idle"])
        let request = try #require(actions.shuttingDown)
        // The dialog's dismissal clears the property before the button's task runs.
        actions.shuttingDown = nil
        await actions.confirmShutDown(request)
        #expect(source.shutDown == ["idle", "live"])
        await actions.keep(SlotSimulatorPresentationTests.sim("kept", .idle))
        #expect(source.kept == ["kept 30"])
        #expect(errors.all.isEmpty)
    }

    /// The detail stays open while its device goes down (#1378): a second Shut Down is not sent.
    @Test func aShutdownInFlightIsNotAskedAgain() async {
        let source = FakeSlotSource(), errors = Errors()
        let (gate, answer) = AsyncStream.makeStream(of: Void.self)
        source.holdShutdowns(until: gate)
        let actions = Self.actions(source, errors: errors)
        let idle = SlotSimulatorPresentationTests.sim("idle", .idle)
        let first = Task { await actions.requestShutDown(idle, usedBy: nil) }
        #expect(await waitFor { source.shutDown == ["idle"] })
        #expect(actions.shutdownsInFlight == ["idle"])
        await actions.requestShutDown(idle, usedBy: nil)
        #expect(source.shutDown == ["idle"], "asked twice")
        answer.finish()
        await first.value
        #expect(actions.shutdownsInFlight.isEmpty)
        await actions.requestShutDown(idle, usedBy: nil)
        #expect(source.shutDown == ["idle", "idle"], "a refused or finished one can be asked again")
    }

    @Test func refusalsAreReported() async {
        let source = FakeSlotSource(), errors = Errors()
        source.fail(with: ProtocolError(code: .notFound, message: "gone"))
        let actions = Self.actions(source, errors: errors)
        await actions.requestShutDown(SlotSimulatorPresentationTests.sim("idle", .idle), usedBy: nil)
        await actions.keep(SlotSimulatorPresentationTests.sim("idle", .idle))
        #expect(errors.all.count == 2)
    }

    @Test func aPromptGoesWithItsSimulatorOrTheQueue() async {
        let actions = Self.actions(FakeSlotSource(), errors: Errors())
        let live = SlotSimulatorPresentationTests.sim("live", .live)
        let present = SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: [live])
        await actions.requestShutDown(live, usedBy: nil)
        actions.reconcile(snapshot: present, isLive: true)
        #expect(actions.shuttingDown != nil)
        actions.reconcile(snapshot: .empty, isLive: true)
        #expect(actions.shuttingDown == nil)
        await actions.requestShutDown(live, usedBy: nil)
        actions.reconcile(snapshot: present, isLive: false)
        #expect(actions.shuttingDown == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct SlotSimulatorShortNameTests {
    private func present(_ name: String, checkout: String? = "ptr-01", outside: Bool = false) -> SlotSimulatorPresentation {
        SlotSimulatorPresentation(
            SlotSimulatorPresentationTests.sim("u", .live, name: name, outside: outside, checkout: checkout),
            owner: nil, now: SlotSimulatorPresentationTests.now)
    }

    @Test func aPercolatorDeviceDropsTheProjectAndCheckoutPrefix() {
        let row = present("ptr-table-for-four-ptr-01-iPhone Duo")
        #expect(row.name == "iPhone Duo")
        #expect(row.accessibilityLabel.hasPrefix("ptr-table-for-four-ptr-01-iPhone Duo, "))
    }

    @Test func aNameWithoutTheCheckoutStaysWhole() {
        #expect(present("iPhone 17 Pro").name == "iPhone 17 Pro")
        #expect(present("ptr-snout-wt-02-iPad", checkout: "ptr-01").name == "ptr-snout-wt-02-iPad")
        #expect(present("ptr-x-ptr-01-", checkout: "ptr-01").name == "ptr-x-ptr-01-")
    }

    @Test func anOutsideDeviceKeepsItsFullName() {
        #expect(present("ptr-table-for-four-ptr-01-iPhone Duo", outside: true).name == "ptr-table-for-four-ptr-01-iPhone Duo")
    }
}
