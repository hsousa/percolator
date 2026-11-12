import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingNotifierTests {
    private func info(_ id: String, quiet: Bool? = nil) -> PairingInfo {
        PairingInfo(id: id, code: "123456", deviceName: "iPhone", expiresAt: Date(timeIntervalSince1970: 0), quiet: quiet)
    }

    @Test func postsAHiddenPromptOnceAndRemovesItWhenResolved() async {
        let center = FakeCenter()
        let notifier = PairingNotifier(center: center)
        await notifier.update(info("a"), notify: true)
        await notifier.update(info("a"), notify: true)
        #expect(center.pairings.count == 1)
        await notifier.update(nil, notify: true)
        #expect(center.removedPairings == ["a"])
    }

    /// #524: past the daemon's hourly allowance a prompt is quiet: shown in a window, never notified.
    @Test func aQuietPromptIsNeverNotified() async {
        let center = FakeCenter()
        let notifier = PairingNotifier(center: center)
        await notifier.update(info("q", quiet: true), notify: true)
        #expect(center.pairings.isEmpty)
        await notifier.update(nil, notify: true)
        #expect(center.removedPairings.isEmpty)
        await notifier.update(info("b", quiet: false), notify: true)
        #expect(center.pairings.count == 1)
    }
}
