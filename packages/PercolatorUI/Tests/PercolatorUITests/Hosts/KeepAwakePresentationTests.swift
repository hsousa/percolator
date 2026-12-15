import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct KeepAwakePresentationTests {
    static func settings(_ keepAwake: Bool?) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, keepAwake: keepAwake)
    }

    @Test func followsThePublishedValue() {
        #expect(KeepAwakePresentation.isOn(Self.settings(true)))
        #expect(!KeepAwakePresentation.isOn(Self.settings(false)))
    }

    /// A daemon before 200 has no such setting (and refuses the key): no toggle, rather than one that fails.
    @Test func offeredOnlyWhenTheHostPublishesIt() {
        #expect(KeepAwakePresentation.isOffered(Self.settings(false)))
        #expect(!KeepAwakePresentation.isOffered(Self.settings(nil)))
        #expect(!KeepAwakePresentation.isOffered(nil))
        #expect(KeepAwakePresentation.isOn(nil), "unknown reads as the daemon's default")
    }

    @Test func saysTheDisplayAndLidStillSleep() {
        let detail = KeepAwakePresentation.detail(locale: Locale(identifier: "en"))
        #expect(detail.contains("display still sleeps") && detail.contains("lid"))
        #expect(!KeepAwakePresentation.title(locale: Locale(identifier: "en")).isEmpty)
    }
}
