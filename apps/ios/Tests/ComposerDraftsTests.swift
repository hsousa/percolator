import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import PercolatorCompanion

/// The shell's composer drafts (#1076).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ComposerDraftsTests {
    @MainActor final class Window {
        var state = ClientSceneState()
        var binding: Binding<ClientSceneState> { Binding(get: { self.state }, set: { self.state = $0 }) }
    }

    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let other = AgentID(host: host, local: "b")
    static let info = AttachmentInfo(id: AttachmentID(hashing: Data([1])), name: "a.png", kind: .image, mimeType: "image/png", size: 1)

    static func connection() throws -> HostConnection {
        let storage = try AppModel.uiTestStorage()
        let hosts = HostsStore(registry: storage.makeRegistry(), identity: storage.makeIdentity(), deviceName: "Test")
        return try hosts.addHost(name: "Studio", url: try #require(URL(string: "ws://127.0.0.1:1")))
    }

    static func scope(_ connection: HostConnection? = nil) throws -> HostScope {
        HostScope(connection: try connection ?? Self.connection(), isUITesting: true, viewing: { [] })
    }

    @Test func aDraftStartsFromTheStoredSceneAndIsKept() throws {
        let window = Window(), scope = try Self.scope(), drafts = ComposerDrafts()
        var stored = ComposerAttachments()
        _ = stored.restore([PromptAttachment(number: 1, id: Self.info.id, info: Self.info)], text: "[Image #1]", currentText: "")
        window.state.setDraft("see [Image #1]", for: Self.agent)
        window.state.setDraftAttachments(stored, for: Self.agent)
        // As after a relaunch: through the encoded scene.
        window.state = try #require(ClientSceneState(encoded: window.state.encoded()))
        let draft = drafts.draft(for: Self.agent, scope: scope, scene: window.binding)
        #expect(draft.text == "see [Image #1]")
        #expect(draft.attachments.items.map(\.info) == [Self.info])
        #expect(drafts.draft(for: Self.agent, scope: scope, scene: window.binding) === draft)
        #expect(drafts.draft(for: Self.other, scope: scope, scene: window.binding) !== draft)
    }

    @Test func typingReachesTheSceneOnFlushAndAttachmentsAtOnce() throws {
        let window = Window(), scope = try Self.scope(), drafts = ComposerDrafts()
        let draft = drafts.draft(for: Self.agent, scope: scope, scene: window.binding)
        draft.setText("hello")
        #expect(window.state.draft(for: Self.agent) == "")
        drafts.flush()
        #expect(window.state.draft(for: Self.agent) == "hello")
        draft.setText("hello there")
        draft.attachStored(Self.info)
        #expect(window.state.draft(for: Self.agent) == "hello there [Image #1]")
        #expect(window.state.draftAttachments(for: Self.agent).items.map(\.info) == [Self.info])
    }

    /// Insert Reference (#1617) adds to what the field holds, typed since the last flush or stored.
    @Test func theFieldsTextIsReadBeforeAFlushAndWithoutItsTab() throws {
        let window = Window(), scope = try Self.scope(), drafts = ComposerDrafts()
        window.state.setDraft("stored", for: Self.other)
        #expect(drafts.text(for: Self.other, on: scope.ref, scene: window.state) == "stored")
        drafts.draft(for: Self.agent, scope: scope, scene: window.binding).setText("typed")
        #expect(drafts.text(for: Self.agent, on: scope.ref, scene: window.state) == "typed")
    }

    /// New Agent's first prompt that couldn't start (#1454): its tab may be on screen already, with an empty composer.
    @Test func aSeededPromptReachesTheComposerShownAndOneMadeLater() throws {
        let window = Window(), drafts = ComposerDrafts()
        let connection = try Self.connection()
        let scope = try Self.scope(connection)
        let shown = drafts.draft(for: Self.agent, scope: scope, scene: window.binding)
        drafts.seed("fix the bug", for: Self.agent, on: scope.ref, scene: window.binding)
        #expect(shown.text == "fix the bug")
        drafts.flush()
        #expect(window.state.draft(for: Self.agent) == "fix the bug", "a flush doesn't bring the empty text back")
        drafts.seed("and this", for: Self.other, on: scope.ref, scene: window.binding)
        #expect(drafts.draft(for: Self.other, scope: scope, scene: window.binding).text == "and this")
    }

    @Test func aReplacedScopeMakesANewDraftFromWhatWasTyped() throws {
        let window = Window(), drafts = ComposerDrafts()
        let connection = try Self.connection()
        let first = try Self.scope(connection), second = try Self.scope(connection)
        let draft = drafts.draft(for: Self.agent, scope: first, scene: window.binding)
        draft.setText("typed")
        let next = drafts.draft(for: Self.agent, scope: second, scene: window.binding)
        #expect(next !== draft)
        #expect(next.text == "typed")
        #expect(next.uploads === second.attachmentUploads.uploads(for: Self.agent))
    }

    @Test func aReplacedScopeKeepsOnlyReadyAttachmentsAndWritesNothingAsItIsRead() throws {
        let window = Window(), drafts = ComposerDrafts()
        let connection = try Self.connection()
        let first = try Self.scope(connection), second = try Self.scope(connection)
        // An upload of the first scope's still running: its token means nothing to the second.
        var stored = ComposerAttachments()
        _ = stored.restore([PromptAttachment(number: 1, id: Self.info.id, info: Self.info)], text: "[Image #1]", currentText: "")
        let token = first.attachmentUploads.uploads(for: Self.agent).start(
            .data(Data([2]), name: "b.png", mimeType: "image/png"), imageSize: .standard)
        _ = stored.add(name: "b.png", kind: .image, size: 1, token: token)
        window.state.setDraftAttachments(stored, for: Self.agent)
        let draft = drafts.draft(for: Self.agent, scope: first, scene: window.binding)
        draft.setText("typed")
        let before = window.state
        let next = drafts.draft(for: Self.agent, scope: second, scene: window.binding)
        #expect(next.attachments.items.map(\.info) == [Self.info])
        #expect(next.text == "typed")
        // Made from a view body: no state is modified there.
        #expect(window.state == before)
        drafts.flush()
        #expect(window.state.draft(for: Self.agent) == "typed")
    }

    @Test func aDeadHostsDraftKeepsTheStoredTextAnotherStillHolds() throws {
        let window = Window(), drafts = ComposerDrafts()
        let live = try Self.scope(), dead = try Self.scope()
        drafts.draft(for: Self.agent, scope: live, scene: window.binding).setText("a")
        _ = drafts.draft(for: Self.agent, scope: dead, scene: window.binding)
        drafts.flush()
        window.state.setDraft("a", for: Self.agent)
        drafts.prune([live.ref: [Self.agent]])
        #expect(window.state.draft(for: Self.agent) == "a")
    }

    @Test func goneAgentsAndHostsDropTheirDraftsOnlyWhenKnownGone() throws {
        let window = Window(), scope = try Self.scope(), drafts = ComposerDrafts()
        let kept = drafts.draft(for: Self.agent, scope: scope, scene: window.binding)
        let gone = drafts.draft(for: Self.other, scope: scope, scene: window.binding)
        kept.setText("a")
        gone.setText("b")
        drafts.flush()
        // Not connected: nothing is known to be gone.
        drafts.prune([scope.ref: nil])
        #expect(drafts.draft(for: Self.other, scope: scope, scene: window.binding) === gone)
        drafts.prune([scope.ref: [Self.agent]])
        #expect(window.state.drafts.count == 1)
        #expect(drafts.draft(for: Self.agent, scope: scope, scene: window.binding) === kept)
        let remade = drafts.draft(for: Self.other, scope: scope, scene: window.binding)
        #expect(remade !== gone)
        #expect(remade.text == "")
        // The host removed.
        drafts.prune([:])
        #expect(window.state.drafts.isEmpty)
        #expect(drafts.draft(for: Self.agent, scope: scope, scene: window.binding) !== kept)
    }
}
