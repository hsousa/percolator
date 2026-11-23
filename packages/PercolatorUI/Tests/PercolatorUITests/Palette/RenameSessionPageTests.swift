import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

private struct Refusal: Error {}

@MainActor private final class RenameLog {
    var sent: [SessionRenameParams] = []
    var failure: (any Error)?
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct RenameSessionPageTests {
    private static let host = HostID(rawValue: "h")
    private static let id = SessionID(host: host, local: "s")

    private func session(workspace: Workspace = .worktree(path: "/w", branch: "claude/fix", baseRef: "main", owned: true)) -> Session {
        Session(
            id: Self.id, projectID: ProjectID(host: Self.host, local: "p"), name: "Fix login", workspace: workspace,
            status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    }

    private func form(_ session: Session, log: RenameLog) throws -> PaletteForm {
        let page = RenameSessionPage.make(session: session) { params in
            if let failure = log.failure { throw failure }
            log.sent.append(params)
        }
        guard case .form(let form) = page.content else { throw Refusal() }
        return form
    }

    @Test func aWorktreeSessionOnABranchHasNameAndBranchFields() throws {
        let form = try form(session(), log: RenameLog())
        #expect(form.fields.map(\.id) == ["name", "branch"])
        #expect(form.fields.map(\.initial) == ["Fix login", "claude/fix"])
    }

    @Test func aRootSessionHasOnlyTheName() throws {
        #expect(try form(session(workspace: .root), log: RenameLog()).fields.map(\.id) == ["name"])
    }

    @Test func untouchedValuesCannotSubmit() throws {
        let form = try form(session(), log: RenameLog())
        let values: PaletteFormValues = ["name": "Fix login", "branch": "claude/fix"]
        #expect(form.validate(values) == PaletteFormValidation(problems: [:], canSubmit: false))
    }

    @Test func aChangedNameCanSubmit() throws {
        let form = try form(session(), log: RenameLog())
        #expect(form.validate(["name": "New", "branch": "claude/fix"]) == PaletteFormValidation(problems: [:], canSubmit: true))
    }

    @Test func aBadBranchShowsItsProblemLiveAndBlocksSubmit() throws {
        let form = try form(session(), log: RenameLog())
        let validation = form.validate(["name": "New", "branch": "bad name"])
        #expect(validation.problems == ["branch": BranchNameRules.Violation.whitespace.description])
        #expect(!validation.canSubmit)
    }

    @Test func aBlankNameCannotSubmit() throws {
        let form = try form(session(), log: RenameLog())
        #expect(!form.validate(["name": "  ", "branch": "claude/fix"]).canSubmit)
    }

    @Test func submitSendsOnlyWhatChanged() async throws {
        let log = RenameLog()
        let form = try form(session(), log: log)
        let error = await form.submit(["name": "New", "branch": "claude/fix"])
        #expect(error == nil)
        #expect(log.sent == [SessionRenameParams(sessionID: Self.id, name: "New", branch: nil)])
    }

    @Test func aTakenBranchComesBackAsInlineText() async throws {
        let log = RenameLog()
        log.failure = ProtocolError(code: .branchExists, message: "")
        let form = try form(session(), log: log)
        let error = await form.submit(["name": "Fix login", "branch": "taken"])
        #expect(error == "A branch with that name already exists.")
    }

    @Test func otherFailuresUseTheUserMessage() async throws {
        let log = RenameLog()
        let failure = ProtocolError(code: .gitFailed, message: "boom")
        log.failure = failure
        let form = try form(session(), log: log)
        #expect(await form.submit(["name": "New", "branch": "claude/fix"]) == ErrorMessage.text(for: failure))
    }

    @Test func submittingWithNothingToSendSendsNothing() async throws {
        let log = RenameLog()
        let form = try form(session(), log: log)
        #expect(await form.submit(["name": "Fix login", "branch": "claude/fix"]) == nil)
        #expect(log.sent.isEmpty)
    }
}
