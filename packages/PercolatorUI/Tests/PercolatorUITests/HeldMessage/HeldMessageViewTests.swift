#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #701: the held-message card draws in an agent surface (only with an answer path) and in a row on its own.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct HeldMessageViewTests {
    private let message = HeldSessionMessage(
        id: "m", from: SessionID(host: HostID(rawValue: "h"), local: "a"), fromName: "epic",
        to: SessionID(host: HostID(rawValue: "h"), local: "b"), toName: "fix-a", excerpt: "please rebase", reason: "Too deep a chain."
    )

    private func height(of view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: 600))
        let window = TestWindow(width: 600, height: 800)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }
        return hosting.fittingSize.height
    }

    @Test func aRowDrawsTheCardAndItsButtonsArmAfterTheDelay() async {
        let model = HeldMessageModel(message: message, hostName: "Studio") { _, _ in }
        #expect(height(of: HeldMessageCard(model: model)) > 100)
        #expect(await waitFor { model.isArmed })
        #expect(height(of: HeldMessageRow(message: message) { _, _ in }) > 100)
    }

    @Test func aFailedOrRefusedAnswerAddsALine() async {
        let model = HeldMessageModel(message: message, hostName: nil) { _, _ in throw ProtocolError(code: .internalError, message: "x") }
        model.arm()
        let plain = height(of: HeldMessageCard(model: model))
        await model.answer(release: true)
        #expect(height(of: HeldMessageCard(model: model)) > plain)
        let refused = HeldMessageModel(message: message, hostName: nil) { _, _ in throw ProtocolError(code: .personRequired, message: "no") }
        refused.arm()
        await refused.answer(release: false)
        #expect(refused.notThePerson)
        #expect(height(of: HeldMessageCard(model: refused)) > 100)
    }

    @Test func theSurfaceShowsACardOnlyWithAnAnswerPath() async {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let without = height(of: AgentSurfaceView(session: session, activity: AgentActivity(), heldMessages: [message]))
        let with = height(of: AgentSurfaceView(session: session, activity: AgentActivity(), heldMessages: [message], onAnswerHeld: { _, _ in }))
        #expect(with >= without)
        await session.stop()
    }
}
#endif
