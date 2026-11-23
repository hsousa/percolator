import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@MainActor private final class ForkLog {
    var previews: [String] = []
    var sent: [SessionForkParams] = []
    var failure: (any Error)?
    var branches: Set<String>? = []
    var branch: String? = "claude/main-fork"
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct ForkSessionPageTests {
    private static let host = HostID(rawValue: "h")
    private static let session = Session(
        id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "main", workspace: .root,
        status: .idle, agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0))
    private static let agent = AgentID(host: host, local: "a")
    private static let target = MessageTarget(rowID: "msg_1#0", kind: .reply, text: "t", isStreaming: false, messageID: "msg_1", forkable: true)

    private func page(git: Bool = true, log: ForkLog) throws -> PaletteForm {
        let request = try #require(ForkRequest(session: Self.session, agentID: Self.agent, target: Self.target))
        let page = ForkSessionPage.make(
            request: request, isGitRepository: git,
            backend: ForkSessionPage.Backend(
                previewBranch: { _, name in
                    log.previews.append(name)
                    return log.branch
                },
                branches: { _ in log.branches },
                fork: { params in
                    if let failure = log.failure { throw failure }
                    log.sent.append(params)
                }))
        guard case .form(let form) = page.content else { throw ForkPageError() }
        return form
    }

    private struct ForkPageError: Error {}

    @Test func aGitProjectOffersTheChoiceTheNameAndAConditionalBranch() throws {
        let form = try page(log: ForkLog())
        #expect(form.fields.map(\.id) == ["workspace", "name", "branch"])
        #expect(form.visibleFields(for: ["workspace": "same", "name": "n"]).map(\.id) == ["workspace", "name"])
        #expect(form.visibleFields(for: ["workspace": "newWorktree", "name": "n"]).map(\.id) == ["workspace", "name", "branch"])
        #expect(form.fields[1].initial == "main fork")
    }

    @Test func aNonGitProjectHasOnlyTheName() throws {
        #expect(try page(git: false, log: ForkLog()).fields.map(\.id) == ["name"])
    }

    @Test func sameWorkspaceSubmitsTheNameAtTheReply() async throws {
        let log = ForkLog()
        let form = try page(log: log)
        let values: PaletteFormValues = ["workspace": "same", "name": " Try this "]
        #expect(form.validate(values) == .valid)
        #expect(await form.submit(values) == nil)
        #expect(log.sent == [SessionForkParams(
            sessionID: Self.session.id, agentID: Self.agent, messageID: "msg_1", workspace: .same, name: "Try this")])
    }

    @Test func aNewWorktreeNeedsABranchFromTheTypedValueOrThePlaceholder() async throws {
        let log = ForkLog()
        let form = try page(log: log)
        var values = PaletteFormValues(values: ["workspace": "newWorktree", "name": "main fork", "branch": ""])
        #expect(!form.validate(values).canSubmit, "no placeholder yet, nothing typed")
        values.placeholders = ["branch": "claude/main-fork"]
        #expect(form.validate(values).canSubmit)
        #expect(await form.submit(values) == nil)
        #expect(log.sent.first?.workspace == .newWorktree(branch: "claude/main-fork"))
        values.values["branch"] = "mine"
        _ = await form.submit(values)
        #expect(log.sent.last?.workspace == .newWorktree(branch: "mine"))
    }

    @Test func aBadBranchShowsItsProblemLive() throws {
        let form = try page(log: ForkLog())
        let validation = form.validate(["workspace": "newWorktree", "name": "n", "branch": "bad name"])
        #expect(validation.problems == ["branch": BranchNameRules.Violation.whitespace.description])
        #expect(!validation.canSubmit)
    }

    @Test func anExistingBranchBlocksOnceTheProjectsBranchesLoaded() async throws {
        let log = ForkLog()
        log.branches = ["taken"]
        let form = try page(log: log)
        let values: PaletteFormValues = ["workspace": "newWorktree", "name": "n", "branch": "taken"]
        #expect(await waitFor { form.validate(values).problems["branch"] == "A branch named taken already exists." })
        #expect(!form.validate(values).canSubmit)
    }

    @Test func theSuggestionPreviewsTheNameOnlyForANewWorktreeAndCachesPerName() async throws {
        let log = ForkLog()
        let form = try page(log: log)
        let suggest = try #require(form.suggest)
        #expect(await suggest(["workspace": "same", "name": "n"]).isEmpty)
        #expect(await suggest(["workspace": "newWorktree", "name": "  "]).isEmpty)
        #expect(log.previews.isEmpty)
        #expect(await suggest(["workspace": "newWorktree", "name": " n "]) == ["branch": "claude/main-fork"])
        #expect(await suggest(["workspace": "newWorktree", "name": "n", "branch": "typing"]) == ["branch": "claude/main-fork"])
        #expect(log.previews == ["n"], "typing a branch never asks the daemon again")
        log.branch = nil
        #expect(await suggest(["workspace": "newWorktree", "name": "other"]).isEmpty, "a failed preview leaves the prompt empty")
    }

    @Test func aRefusalComesBackInlineWithItsWording() async throws {
        let log = ForkLog()
        log.failure = ProtocolError(code: .worktreeMissing, message: "gone")
        let form = try page(log: log)
        let error = await form.submit(["workspace": "same", "name": "n"])
        #expect(error == "This session's worktree was removed, so it can't be forked.")
        log.failure = ProtocolError(code: .forkPointNotFound, message: "no point")
        #expect(await form.submit(["workspace": "same", "name": "n"]) != nil)
    }
}
