import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Rename Agent (#1454).
@MainActor @Suite(.timeLimit(.minutes(1))) struct RenameAgentPageTests {
    private func session(name: String? = nil, siblings: Int = 0) -> Session {
        var session = PaletteFixtures.session("s", name: "S", project: "p")
        session.agents[0].name = name
        session.agents[0].title = "Fix login"
        for index in 0 ..< siblings {
            session.agents.append(Agent(
                id: AgentID(host: PaletteFixtures.localID, local: "x\(index)"), conversationID: nil, previousConversationIDs: []))
        }
        return session
    }

    private func form(_ session: Session, rename: @escaping @MainActor @Sendable (String?) async throws -> Void = { _ in }) throws -> PaletteForm {
        let page = try #require(RenameAgentPage.make(agent: session.agents[0].id, in: session, providerName: "Claude", rename: rename))
        guard case .form(let form) = page.content else { throw ProtocolError(code: .internalError, message: "not a form") }
        return form
    }

    @Test func thePlaceholderIsTheNameItHasWithoutOne() throws {
        #expect(try form(session()).fields[0].placeholder == "Claude")
        #expect(try form(session(name: "Reviewer")).fields[0].placeholder == "Claude")
        #expect(try form(session(name: "Reviewer", siblings: 1)).fields[0].placeholder == "Fix login")
        #expect(try form(session(name: "Reviewer")).fields[0].initial == "Reviewer")
    }

    @Test func onlyAChangeIsSentAndAnEmptyNameGivesTheAutomaticOneBack() async throws {
        var sent: [String?] = []
        let form = try form(session(name: "Reviewer")) { sent.append($0) }
        #expect(!form.validate(["name": " Reviewer "]).canSubmit)
        #expect(form.validate(["name": ""]).canSubmit)
        #expect(await form.submit(["name": " Tester "]) == nil)
        #expect(await form.submit(["name": "  "]) == nil)
        #expect(sent == ["Tester", nil])
    }

    @Test func aRefusalShowsOnTheForm() async throws {
        let form = try form(session()) { _ in throw ProtocolError(code: .notFound, message: "gone") }
        #expect(await form.submit(["name": "x"]) != nil)
    }

    @Test func aClosedAgentOrAnArchivedSessionHasNoPage() {
        var session = session()
        #expect(RenameAgentPage.make(agent: AgentID(host: PaletteFixtures.localID, local: "gone"), in: session, providerName: "", rename: { _ in }) == nil)
        session.status = .archived
        #expect(RenameAgentPage.make(agent: session.agents[0].id, in: session, providerName: "", rename: { _ in }) == nil)
    }
}
