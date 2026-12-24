import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// A simulator that keeps the Mac busy (#1573): its notification, its row's and the card's marks.
@Suite(.timeLimit(.minutes(1))) struct SimulatorHighCPUPresentationTests {
    static let locale = Locale(identifier: "en_US")

    static func busy(_ udid: String = "U", name: String = "Lab iPad", outside: Bool = true, cpu: Double? = 1_420) -> BootedSimulator {
        BootedSimulator(
            udid: udid, name: name, checkout: outside ? nil : "ptr-03", outside: outside, reason: outside ? .outside : .test,
            cpuPercent: cpu, highCPUSince: Date(timeIntervalSince1970: 0))
    }

    static func notice(_ simulator: BootedSimulator, session: String? = nil, cores: Int = 18) -> HelperNotice {
        SimulatorHighCPUPresentation.notice(for: SimulatorHighCPU(simulator: simulator, cores: cores), session: session, locale: locale)
    }

    @Test func anOutsideOneSaysItIsNotPercolators() {
        let notice = Self.notice(Self.busy())
        #expect(notice.title == "High CPU: Lab iPad")
        #expect(notice.body == "This simulator is using about 14 of your Mac's 18 CPU cores and has been busy for minutes. "
            + "It isn't one of Percolator's simulators. "
            + "Click to see it in the build queue, where you can shut it down.")
    }

    @Test func anOutsideOneInUseHereSaysNothingOfItsOwner() {
        var simulator = Self.busy()
        simulator.reason = .live
        #expect(Self.notice(simulator).body == "This simulator is using about 14 of your Mac's 18 CPU cores and has been busy for minutes. "
            + "Click to see it in the build queue, where you can shut it down.")
    }

    @Test func anOwnedOneNamesItsSessionElseItsCheckout() {
        let simulator = Self.busy(name: "ptr-snout-ptr-03-iPad Pro", outside: false)
        #expect(Self.notice(simulator, session: "Screenshots").title == "High CPU: iPad Pro")
        #expect(Self.notice(simulator, session: "Screenshots").body.contains("It belongs to Screenshots."))
        #expect(Self.notice(simulator).body.contains("It belongs to ptr-03."))
    }

    /// Process times can add up to a little more than the cores there are.
    @Test func theCoresStayWithinTheMacs() {
        #expect(Self.notice(Self.busy(cpu: 2_445)).body.contains("about 18 of your Mac's 18"))
        #expect(Self.notice(Self.busy(cpu: nil)).body.contains("about 1 of your Mac's 18"))
    }

    @Test func theIdentifierLeadsBackToTheSimulator() {
        #expect(Self.notice(Self.busy("U-1")).identifier == "sim-cpu|U-1")
        #expect(SimulatorHighCPUPresentation.udid(ofIdentifier: "sim-cpu|U-1") == "U-1")
        #expect(SimulatorHighCPUPresentation.udid(ofIdentifier: LowSpacePresentation.identifier(volumePath: "/")) == nil)
    }

    @Test func aCalmOrGoneSimulatorsNoticeIsTakenBack() {
        var calm = Self.busy("A")
        calm.highCPUSince = nil
        let before = SimulatorHighCPUPresentation.busy([Self.busy("A"), Self.busy("B"), Self.busy("C")])
        let after = SimulatorHighCPUPresentation.busy([calm, Self.busy("C"), Self.busy("D")])
        #expect(after == ["C", "D"])
        #expect(SimulatorHighCPUPresentation.retracted(from: before, to: after) == ["sim-cpu|A", "sim-cpu|B"])
        #expect(SimulatorHighCPUPresentation.busy(nil).isEmpty)
    }

    @Test func theRowAndTheDetailCarryAMarkBesideTheReason() {
        let now = Date(timeIntervalSince1970: 200)
        let row = SlotSimulatorPresentation(Self.busy(), owner: nil, now: now)
        #expect(row.chip?.text == "Outside")
        #expect(row.warning?.text == "High CPU")
        #expect(row.warning?.tint == .red)
        #expect(row.accessibilityLabel == "Lab iPad, outside Percolator, Outside, High CPU")
        #expect(SlotSimulatorDetail(Self.busy(), owner: nil, keptBySession: nil, now: now).warning == row.warning)
        var calm = Self.busy()
        calm.highCPUSince = nil
        #expect(SlotSimulatorPresentation(calm, owner: nil, now: now).warning == nil)
    }

    @Test func theCardCountsTheBusyOnes() {
        var calm = Self.busy("B")
        calm.highCPUSince = nil
        let face = BuildQueueFace(snapshot: SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: [Self.busy("A"), calm]))
        #expect(face.counts.map(\.kind) == [.simulators, .highCPU])
        #expect(face.counts.last?.symbol == "exclamationmark.triangle")
        #expect(face.spoken == "2 simulators, 1 with high CPU")
    }

    @Test func aRequestWaitsForTheFirstLookAndNotForever() {
        let start = ContinuousClock.now
        let request = BuildQueueRequest(simulator: "A", now: start)
        func snapshot(_ simulators: [BootedSimulator]?) -> SlotSnapshot { SlotSnapshot(revision: 1, pools: [], jobs: [], simulators: simulators) }
        #expect(request.answer(isLive: false, snapshot: snapshot([Self.busy("A")]), now: start) == .wait)
        #expect(request.answer(isLive: true, snapshot: snapshot(nil), now: start) == .wait, "the daemon hasn't looked yet")
        #expect(request.answer(isLive: true, snapshot: snapshot([Self.busy("A")]), now: start) == .simulator("A"))
        #expect(request.answer(isLive: true, snapshot: snapshot([Self.busy("B")]), now: start) == .list, "shut down meanwhile")
        #expect(request.answer(isLive: true, snapshot: snapshot([]), now: start) == .drop, "no card to open")
        let late = start + BuildQueueRequest.lifetime
        #expect(request.answer(isLive: true, snapshot: snapshot([Self.busy("A")]), now: late) == .drop)
        #expect(request.answer(isLive: false, snapshot: snapshot(nil), now: late) == .drop)
    }

    @Test func aLinkOpensTheQueueOnItsSimulatorEvenWhenItAlreadyShows() {
        var queue = BuildQueuePresentation()
        queue.show(.simulator("A"))
        #expect(queue.isOpen && queue.selection == .simulator("A"))
        queue.show(.simulator("A"))
        #expect(queue.isOpen && queue.selection == .simulator("A"))
    }
}
