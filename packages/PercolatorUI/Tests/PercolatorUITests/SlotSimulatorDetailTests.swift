import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The simulator detail's wording (#1308).
@Suite(.timeLimit(.minutes(1))) struct SlotSimulatorDetailTests {
    private static let now = Date(timeIntervalSince1970: 10_000)
    private static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private static let owner = SlotSimulatorOwner(
        project: "game", session: "Touch controls",
        tile: SlotProjectTile(project: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "game", icon: .default, tint: nil))

    private static func device(
        _ reason: BootedSimulatorReason = .idle, name: String = "ptr-game-ipad", type: String? = "iPad Pro 13-inch",
        outside: Bool = false, keptBy: SessionID? = nil, keptAt: Date? = nil, next: Date? = nil, overCap: Bool? = nil
    ) -> BootedSimulator {
        BootedSimulator(
            udid: "U-1", name: name, deviceType: type, runtime: "iOS 27.1", outside: outside, reason: reason,
            bootedAt: now.addingTimeInterval(-41 * 60), lastUsedAt: now.addingTimeInterval(-6 * 60),
            keptUntil: reason == .kept ? now.addingTimeInterval(24 * 60) : nil, keptBySessionID: keptBy, nextShutdownAt: next,
            keptAt: keptAt, nextShutdownOverCap: overCap)
    }

    private static func detail(_ device: BootedSimulator, keptBySession: String? = "Touch controls") -> SlotSimulatorDetail {
        SlotSimulatorDetail(device, owner: owner, keptBySession: keptBySession, now: now) { "t\(Int($0.timeIntervalSince1970))" }
    }

    @Test func theHeaderNamesTheTypeThenTheRuntimeAndTheRegistryName() {
        let detail = Self.detail(Self.device())
        #expect(detail.title == "iPad Pro 13-inch")
        #expect(detail.subtitle == "iOS 27.1 · ptr-game-ipad")
        #expect(detail.chip?.text == "Idle 6 min")
        #expect(detail.keptBy == nil)
        #expect(detail.symbol == "ipad")
    }

    @Test func aDeviceNamedAsItsTypeShowsItsUDID() {
        let detail = Self.detail(Self.device(name: "iPhone 18 Pro", type: "iPhone 18 Pro", outside: true))
        #expect(detail.title == "iPhone 18 Pro")
        #expect(detail.subtitle == "iOS 27.1 · U-1")
        #expect(detail.symbol == "iphone")
    }

    @Test func withoutATypeTheNameIsTheTitle() {
        let detail = Self.detail(Self.device(name: "mine", type: nil))
        #expect(detail.title == "mine")
        #expect(detail.subtitle == "iOS 27.1 · U-1")
    }

    @Test(arguments: [("Apple Watch Ultra", "applewatch"), ("Apple TV 4K", "appletv"), ("Apple Vision Pro", "visionpro")])
    func thePlaceholderSymbolFollowsTheType(_ type: String, _ symbol: String) {
        #expect(Self.detail(Self.device(type: type)).symbol == symbol)
    }

    @Test func aPinSaysWhoKeepsItOnlyWhileItIsTheReason() {
        let at = Date(timeIntervalSince1970: 8000)
        #expect(Self.detail(Self.device(.kept, keptBy: Self.session, keptAt: at)).keptBy == "Kept by Touch controls' handoff at t8000")
        #expect(Self.detail(Self.device(.kept)).keptBy == "Kept by you")
        #expect(Self.detail(Self.device(.live, keptBy: Self.session, keptAt: at)).keptBy == nil)
    }

    @Test func anOlderDaemonOrAnUnknownSessionStillSaysWhoKeepsIt() {
        #expect(Self.detail(Self.device(.kept, keptBy: Self.session)).keptBy == "Kept by Touch controls' handoff")
        #expect(Self.detail(Self.device(.kept, keptBy: Self.session), keptBySession: "Level editor").keptBy == "Kept by Level editor's handoff")
        #expect(Self.detail(Self.device(.kept, keptBy: Self.session), keptBySession: nil).keptBy == "Kept by a session's handoff")
    }

    @Test func nextSaysWhenAndWhy() {
        let at = Date(timeIntervalSince1970: 12_000)
        let cap = Self.detail(Self.device(next: at, overCap: true))
        #expect(cap.next == "Shut down at t12000 unless used (over cap)")
        #expect(cap.nextShort == "shuts down at t12000")
        #expect(Self.detail(Self.device(next: at, overCap: false)).next == "Shut down at t12000 unless used (idle)")
        #expect(Self.detail(Self.device(next: at)).next == "Shut down at t12000 unless used")
        let stays = Self.detail(Self.device(.live))
        #expect(stays.next == "Stays booted while in use")
        #expect(stays.nextShort == "stays booted while in use")
    }

    @Test func bootedCountsTheMinutes() {
        let detail = Self.detail(Self.device())
        #expect(detail.booted == "41 min ago · last used 6 min ago")
        #expect(detail.bootedShort == "41 min ago")
        #expect(SlotSimulatorDetail.ago(Self.now.addingTimeInterval(-30), now: Self.now) == "<1 min ago")
        var unknown = Self.device()
        unknown.bootedAt = nil
        unknown.lastUsedAt = nil
        #expect(Self.detail(unknown).booted == nil)
        unknown.lastUsedAt = Self.now
        #expect(Self.detail(unknown).booted == "last used <1 min ago")
    }

    @Test func anOwnedDeviceNamesItsSessionAndOffersToOpenIt() {
        let detail = Self.detail(Self.device())
        #expect(detail.session == "game · Touch controls")
        #expect(detail.sessionName == "Touch controls")
        #expect(detail.showsOpenInSession)
    }

    @Test func anOutsideDeviceHasNoSessionAndNoOpenInSession() {
        let detail = Self.detail(Self.device(.outside, outside: true))
        #expect(detail.session == nil)
        #expect(detail.sessionName == nil)
        #expect(!detail.showsOpenInSession)
    }

    @Test func theForegroundAppPictureAgeAndSummaryLine() throws {
        #expect(SlotSimulatorDetail.foreground("com.example.game") == "com.example.game (foreground)")
        #expect(SlotSimulatorDetail.pictureAge(Self.now.addingTimeInterval(-12.6), now: Self.now) == "12 s ago")
        #expect(SlotSimulatorDetail.pictureAge(Self.now.addingTimeInterval(5), now: Self.now) == "0 s ago")
        let samples = [
            SlotTimelineSample(at: Self.now, cpuPercent: 40, footprintBytes: 3_400_000_000, processes: 300),
            SlotTimelineSample(at: Self.now, cpuPercent: 3, footprintBytes: 2_900_000_000, processes: 214),
        ]
        let summary = try #require(SlotSampleSummary(samples: samples))
        #expect(summary.line == "CPU 3% · Memory 2.9 GB (peak 3.4 GB) · 214 processes")
    }
}
