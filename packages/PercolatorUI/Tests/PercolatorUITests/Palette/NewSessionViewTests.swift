#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// The New Session page drawn in a window (#866): it lays out with its header, error, composer and status bar, and
/// reads the project's branches as it appears. Its ids and keys: `NewSessionUITests` (app).
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewSessionViewTests {
    @Test func thePageDrawsAndLoadsTheBranchesAsItAppears() async {
        let source = FakeNewSessionSource()
        let project = PaletteFixtures.project("p1", name: "App")
        source.projects = [project]
        source.providers = [NewSessionDraftTests.claude, NewSessionDraftTests.codex]
        source.branches[project.id] = ProjectBranches(branches: [BranchInfo(name: "feature")], defaultBase: "main")
        source.refusal = ProtocolError(code: .branchExists, message: "taken")
        let draft = NewSessionDraft(host: .local, project: project.id, source: source)
        _ = await draft.create(prompt: "p")
        #expect(draft.error != nil, "the page draws its error too")
        let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []), page: draft.page)

        let hosting = NSHostingView(rootView: NewSessionView(model: model, draft: draft))
        let window = TestWindow(width: 640, height: 420)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitFor { draft.branches.baseChoices == ["main", "feature"] }, "the page didn't read the branches")
        #expect(hosting.fittingSize.height > 0)
        window.contentView = nil
    }

    /// The issue's line above the message (#1617) takes room of its own.
    @Test func anIssuesDraftDrawsItsLine() async throws {
        let source = FakeNewSessionSource()
        let project = PaletteFixtures.project("p1", name: "App")
        source.projects = [project]
        source.providers = [NewSessionDraftTests.claude]
        let item = try WorkItemDraftsTests.item()
        let draft = try #require(WorkItemDrafts().draft(for: item, title: "Crash", on: .local, source: source, project: project.id))
        let plain = NewSessionDraft(host: .local, project: project.id, source: source)
        plain.seed(draft.prompt)
        func height(_ draft: NewSessionDraft) -> CGFloat {
            let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []), page: draft.page)
            let hosting = NSHostingView(rootView: NewSessionView(model: model, draft: draft))
            hosting.layoutSubtreeIfNeeded()
            return hosting.fittingSize.height
        }
        #expect(height(draft) > height(plain))
    }

    @Test func theComposerTakesFocusBackWhenTheOptionsListCloses() async {
        let source = FakeNewSessionSource()
        let project = PaletteFixtures.project("p1", name: "App")
        source.projects = [project]
        source.providers = [NewSessionDraftTests.claude]
        source.branches[project.id] = ProjectBranches(branches: [], defaultBase: "main")
        let draft = NewSessionDraft(host: .local, project: project.id, source: source)
        let model = PaletteModel(plugins: [], context: PaletteContext(windowHost: .local, hosts: []), page: draft.page)
        let hosting = NSHostingView(rootView: NewSessionView(model: model, draft: draft))
        let window = TestWindow(width: 640, height: 420)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        #expect(await waitFor { window.firstResponder is ComposerNSTextView }, "the composer never took focus")

        #expect(model.handle(.commandK))
        await runMainLoop(for: 0.2)
        // The options list's own field takes the keyboard.
        window.makeFirstResponder(nil)
        #expect(!(window.firstResponder is ComposerNSTextView))
        await runMainLoop(for: 0.2)
        #expect(model.handle(.escape))
        #expect(model.actionList == nil)
        #expect(await waitFor { window.firstResponder is ComposerNSTextView }, "focus didn't return to the composer")
        window.contentView = nil
    }
}
#endif
