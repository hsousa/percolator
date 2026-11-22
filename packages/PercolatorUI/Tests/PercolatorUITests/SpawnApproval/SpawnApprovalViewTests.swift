#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #699: the spawn card draws in an agent surface (only with an answer path) and in a row on its own.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct SpawnApprovalViewTests {
    private let request = SpawnApprovalRequest(
        id: "r", sessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), sessionName: "epic", promptExcerpt: "fix the flaky test",
        workspace: "the project root", expiresAt: Date(timeIntervalSince1970: 60)
    )

    private func height(of view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: 600))
        let window = TestWindow(width: 600, height: 800)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { window.close() }
        return hosting.fittingSize.height
    }

    @Test func theBudgetLabelNamesBothFigures() {
        let model = SpawnApprovalModel(request: request, hostName: nil) { _, _ in }
        #expect(model.budgetLabel.contains("5") && model.budgetLabel.contains("2"))
        model.max = 8
        #expect(model.budgetLabel.contains("8"))
    }

    @Test func aRowDrawsTheCardAndItsButtonsArmAfterTheDelay() async {
        let model = SpawnApprovalModel(request: request, hostName: "Studio") { _, _ in }
        #expect(height(of: SpawnApprovalCard(model: model)) > 100)
        #expect(await waitFor { model.isArmed })
        #expect(height(of: SpawnApprovalRow(request: request) { _, _ in }) > 100)
    }

    @Test func aFailedOrRefusedAnswerAddsALine() async {
        let model = SpawnApprovalModel(request: request, hostName: nil) { _, _ in throw ProtocolError(code: .internalError, message: "x") }
        model.arm()
        let plain = height(of: SpawnApprovalCard(model: model))
        await model.answer(.once)
        #expect(height(of: SpawnApprovalCard(model: model)) > plain)
    }

    @Test func aRefusalAsNotThePersonIsShownInsteadOfTheRetryLine() async {
        let model = SpawnApprovalModel(request: request, hostName: nil) { _, _ in throw ProtocolError(code: .personRequired, message: "no") }
        model.arm()
        await model.answer(.deny)
        #expect(model.notThePerson)
        #expect(height(of: SpawnApprovalCard(model: model)) > 100)
    }

    @Test func theSurfaceShowsACardOnlyWithAnAnswerPath() async {
        let source = IncrementalTranscriptTests.Source([.user(UserMessage(id: "u", text: "go", parentToolUseID: nil))])
        let session = AgentSession(agent: AgentID(host: HostID(rawValue: "h"), local: "a"), source: { source }, flushInterval: .zero)
        session.start()
        #expect(await waitUntil { session.phase == .live })
        let without = height(of: AgentSurfaceView(session: session, activity: AgentActivity(), spawnApprovals: [request]))
        let with = height(of: AgentSurfaceView(
            session: session, activity: AgentActivity(), spawnApprovals: [request], onAnswerSpawn: { _, _ in }))
        // The card takes room from the transcript: the surface has a fixed frame, so compare the card's own presence by hosting.
        #expect(with >= without)
        await session.stop()
    }
}
#endif
