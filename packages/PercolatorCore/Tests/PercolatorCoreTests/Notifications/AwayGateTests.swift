import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1127: whether a phone gets a push = whether the person is away from every Mac client. Times are the gate's clock.
@Suite(.timeLimit(.minutes(1))) struct AwayGateTests {
    static let macA = UUID(), macB = UUID(), phone = UUID()

    final class SettingsBox: Sendable {
        let value = Mutex(AwayGate.Settings(awayAfter: .seconds(120), lockCountsAsAway: true))
        func withLock(_ body: (inout AwayGate.Settings) -> Void) { value.withLock { body(&$0) } }
    }

    final class Rig: Sendable {
        let clock = ManualClock()
        let settings = SettingsBox()
        let gate: AwayGate

        init() {
            let settings = settings
            gate = AwayGate(settings: { settings.value.withLock { $0 } }, clock: clock)
        }

        /// Moves the clock to `seconds` after the gate started.
        func at(_ seconds: Int) {
            clock.advance(by: .seconds(seconds) - clock.now.offset)
        }

        func mac(_ state: ClientActivityState, idle: Int? = nil, allowed: Bool? = nil, _ connection: UUID = AwayGateTests.macA) {
            gate.heard(ClientActivityParams(state: state, idleSeconds: idle, notificationsAllowed: allowed), kind: .mac, connection: connection)
        }

        func away(_ kind: NotificationKind = .waiting) -> Bool { gate.isAway(for: kind) }
    }

    @Test func noMacClientIsAway() {
        let rig = Rig()
        #expect(rig.away(.waiting))
        #expect(rig.away(.finished))
    }

    @Test func anActiveMacIsPresentWhileItKeepsReporting() {
        let rig = Rig()
        rig.mac(.active, allowed: true)
        rig.at(60)
        #expect(!rig.away())
        rig.mac(.active, allowed: true)
        rig.at(120)
        #expect(!rig.away())
    }

    @Test func anActiveReportThatStopsRefreshingGoesStale() {
        let rig = Rig()
        rig.mac(.active)
        rig.at(Int(ClientActivityRules.activeStaleAfter.components.seconds) - 1)
        #expect(!rig.away(), "within the refresh window")
        rig.at(Int(ClientActivityRules.activeStaleAfter.components.seconds))
        #expect(rig.away(), "a sleeping Mac's last active report no longer holds pushes back")
    }

    @Test func aStaleActiveReportStillWaitsOutALongerThreshold() {
        let rig = Rig()
        rig.settings.withLock { $0.awayAfter = .seconds(600) }
        rig.mac(.active)
        rig.at(300)
        #expect(!rig.away())
        rig.at(600)
        #expect(rig.away())
    }

    @Test func idleBelowTheThresholdIsPresentAndAboveIsAway() {
        let rig = Rig()
        rig.at(30)
        rig.mac(.idle, idle: 30)
        rig.at(119)
        #expect(!rig.away())
        rig.at(120)
        #expect(rig.away())
        #expect(rig.away(.finished))
    }

    @Test func idleWithoutSecondsCountsFromTheReport() {
        let rig = Rig()
        rig.at(30)
        rig.mac(.idle)
        rig.at(149)
        #expect(!rig.away())
        rig.at(150)
        #expect(rig.away())
    }

    @Test func theThresholdFollowsTheSetting() {
        let rig = Rig()
        rig.mac(.idle, idle: 0)
        rig.at(130)
        #expect(rig.away())
        rig.settings.withLock { $0.awayAfter = .seconds(600) }
        #expect(!rig.away())
    }

    @Test func aLockedMacIsAwayAtOnceForNeedsYouKindsOnly() {
        let rig = Rig()
        rig.mac(.locked, idle: 0)
        rig.at(1)
        #expect(rig.away(.waiting))
        #expect(rig.away(.browserApproval))
        #expect(!rig.away(.finished), "other kinds wait out the threshold")
        rig.at(120)
        #expect(rig.away(.finished))
    }

    @Test func aLockedMacWithTheSettingOffWaitsOutTheThreshold() {
        let rig = Rig()
        rig.settings.withLock { $0.lockCountsAsAway = false }
        rig.mac(.locked, idle: 0)
        rig.at(1)
        #expect(!rig.away())
        rig.at(120)
        #expect(rig.away())
    }

    @Test func aMacThatCantShowNotificationsCountsAsAway() {
        let rig = Rig()
        rig.mac(.active, allowed: false)
        #expect(rig.away())
        rig.mac(.active, allowed: true)
        #expect(!rig.away())
    }

    @Test func thePhoneForegroundedAfterTheMacIsAwayUntilTheMacSeesInputAgain() {
        let rig = Rig()
        rig.mac(.active)
        rig.at(10)
        rig.gate.heard(ClientActivityParams(state: .active), kind: .ios, connection: Self.phone)
        rig.at(11)
        #expect(rig.away(.finished))
        rig.at(20)
        rig.mac(.active)
        #expect(!rig.away(.finished))
    }

    @Test func theMacGoingIdleAfterThePhoneWasUsedKeepsThePhoneInUse() {
        let rig = Rig()
        rig.mac(.active)
        rig.at(10)
        rig.gate.phoneUsed()
        // The Mac's own active -> idle report, no new input since 0: the phone is still what the person uses.
        rig.at(30)
        rig.mac(.idle, idle: 30)
        rig.at(31)
        #expect(rig.away(.finished))
        // Locked after the phone use: still away.
        rig.mac(.locked, idle: 31)
        #expect(rig.away(.finished))
    }

    @Test func aPromptFromThePhoneIsUsingThePhone() {
        let rig = Rig()
        rig.mac(.active)
        rig.at(5)
        rig.gate.phoneUsed()
        #expect(rig.away())
    }

    @Test func thePhoneBeforeTheMacsLastInputChangesNothing() {
        let rig = Rig()
        rig.gate.heard(ClientActivityParams(state: .active), kind: .ios, connection: Self.phone)
        rig.at(1)
        rig.mac(.active)
        #expect(!rig.away())
    }

    @Test func otherClientKindsNeverCount() {
        let rig = Rig()
        for kind in [ClientKind.cli, .test, .tool] {
            rig.gate.heard(ClientActivityParams(state: .active), kind: kind, connection: UUID())
        }
        #expect(rig.away())
    }

    @Test func anyPresentMacOfSeveralKeepsThePushOff() {
        let rig = Rig()
        rig.mac(.locked, Self.macA)
        rig.mac(.active, Self.macB)
        rig.at(1)
        #expect(!rig.away())
        rig.at(30)
        rig.mac(.idle, idle: 30, Self.macB)
        rig.at(60)
        #expect(!rig.away(), "B idle below the threshold")
        rig.at(120)
        #expect(rig.away(), "A locked, B idle past the threshold")
    }

    @Test func aClosedConnectionIsForgotten() {
        let rig = Rig()
        rig.mac(.active)
        #expect(!rig.away())
        rig.gate.connectionEnded(Self.macA)
        #expect(rig.away())
    }

    @Test func theRoutingSeamAsksTheSameRule() async {
        let rig = Rig()
        rig.mac(.idle, idle: 0)
        rig.at(60)
        #expect(await !rig.gate.isAway(device: "d", kind: .waiting))
        rig.at(500)
        #expect(await rig.gate.isAway(device: "d", kind: .waiting))
    }

    @Test(arguments: [(2, true), (15, false)])
    func settingsComeFromTheResolvedConfig(_ minutes: Int, _ lock: Bool) {
        var config = ResolvedConfig(PercolatorConfig())
        config.pushAwayAfterMinutes = minutes
        config.pushLockCountsAsAway = lock
        #expect(AwayGate.Settings(config) == AwayGate.Settings(awayAfter: .seconds(minutes * 60), lockCountsAsAway: lock))
    }
}
