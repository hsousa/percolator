import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #987: the entrances both hosts play are decided in the core: a row inserted live enters live, and a sent prompt
/// landing where its `.sending` row was drawn already sprang in, so it never springs again.
@MainActor @Suite(.timeLimit(.minutes(1))) struct TranscriptHostCoreMotionTests {
    typealias Core = TranscriptHostCoreTests

    static func prompt(_ id: String) -> TranscriptRow { .prompt(UserMessage(id: id, text: "Go on", parentToolUseID: nil)) }
    static func sending(_ id: String) -> TranscriptRow { .sending(UserMessage(id: id, text: "Go on", parentToolUseID: nil)) }

    /// A filled, pinned core in a window with the text motions on.
    static func live() -> (TranscriptHostCore, Core.FakeViewport) {
        let (core, viewport) = Core.make()
        viewport.isInWindow = true
        core.reduceMotionOverride = false
        core.textMotion = true
        Core.update(core, [Core.text("a")])
        viewport.drain()
        return (core, viewport)
    }

    @Test func aPromptInsertedLiveEntersLive() {
        let (core, viewport) = Self.live()  // the core holds its viewport weakly
        Core.update(core, [Core.text("a"), Self.prompt("p")], follow: 1)
        #expect(core.enteringLive.contains("p"))
        withExtendedLifetime(viewport) {}
    }

    @Test func aSentPromptLandingInPlaceOfItsSendingRowDoesNotEnterAgain() {
        let (core, viewport) = Self.live()
        Core.update(core, [Core.text("a"), Self.sending("s")], follow: 1)
        Core.update(core, [Core.text("a"), Self.prompt("p")], follow: 1)
        #expect(core.items.contains { $0.id == "p" })
        #expect(!core.enteringLive.contains("p"))
        withExtendedLifetime(viewport) {}
    }

    @Test func historyAndMotionOffNeverEnterLive() {
        let (core, viewport) = Core.make()
        viewport.isInWindow = true
        core.textMotion = false
        Core.update(core, [Core.text("a")])
        Core.update(core, [Core.text("a"), Self.prompt("p")], follow: 1)
        #expect(core.items.contains { $0.id == "p" })
        #expect(core.enteringLive.isEmpty)
    }
}
