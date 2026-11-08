import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct UserMessageTests {
    @Test func accountErrorsHaveTheirOwnTextAndKeepTheDaemonsDetail() {
        let locked = UserMessage.text(for: ProtocolError(code: .accountLocked, message: "main already has a conversation"))
        #expect(locked.hasPrefix("The session's account can't change"))
        #expect(locked.hasSuffix("(main already has a conversation)"))
        #expect(UserMessage.text(for: ProtocolError(code: .accountUnavailable, message: "")) == "The session's Claude account isn't available.")
        #expect(UserMessage.text(for: ProtocolError(code: .accountExists, message: "")) == "An account with that name already exists.")
    }

    @Test func anInvalidSettingsFileHasItsOwnText() {
        #expect(UserMessage.text(for: ProtocolError(code: .configFileInvalid, message: "")) == "A settings file in this project isn't valid JSON5.")
        let named = UserMessage.text(for: ProtocolError(code: .configFileInvalid, message: ".percolator.json isn't valid JSON5: bad"))
        #expect(named.hasPrefix("A settings file in this project isn't valid JSON5."))
    }

    @Test func onlyThePinnedRefusalAsksToRemoveAnyway() {
        #expect(UserMessage.pinnedAccountRefusal(ProtocolError(code: .accountInUse, message: "2 sessions use this account")) == "2 sessions use this account")
        #expect(UserMessage.pinnedAccountRefusal(ProtocolError(code: .accountInUse, message: "1 session uses this account")) == "1 session uses this account")
        // Detected by the code, never by the daemon's wording.
        #expect(UserMessage.pinnedAccountRefusal(ProtocolError(code: .invalidRequest, message: "2 sessions use this account")) == nil)
        #expect(UserMessage.pinnedAccountRefusal(ProtocolError(code: .notFound, message: "No account work.")) == nil)
    }

    @Test func hostErrorsHaveTheirOwnText() {
        #expect(UserMessage.text(for: HostRegistryError.duplicateURL) == "A host with that URL is already added.")
        #expect(UserMessage.text(for: HostRegistryError.invalidHeader) == "A header name or value isn't valid.")
        #expect(UserMessage.text(for: HostsStoreError.noChangedHostKey) == "The host's key hasn't changed.")
    }

    @Test func invalidBranchNameShowsTheDaemonsReasonOrTheFallback() {
        let reason = "Invalid branch name \"a..b\": A branch name can't contain \"..\"."
        #expect(UserMessage.text(for: ProtocolError(code: .invalidBranchName, message: reason)) == reason)
        #expect(UserMessage.text(for: ProtocolError(code: .invalidBranchName, message: "")) == "That isn't a valid branch name.")
    }

    @Test func branchCodesHaveTheirOwnText() {
        #expect(UserMessage.text(for: ProtocolError(code: .branchExists, message: "")) == "A branch with that name already exists.")
        #expect(UserMessage.text(for: ProtocolError(code: .branchCheckedOut, message: "in /w"))
            == "That branch is already checked out in another worktree. (in /w)")
    }

    /// Only an agent's request gets `browserTaken` (#319): the text names the person, never "you".
    @Test func browserTakenSaysThePersonTookTheTab() {
        #expect(UserMessage.text(for: ProtocolError(code: .browserTaken, message: ""))
            == "The person took control of this browser tab. Read the page again, then retry.")
    }

    @Test func providerUnavailableNamesTheReason() {
        #expect(UserMessage.text(for: ProtocolError(code: .providerUnavailable, message: "codex not found"))
            == "That agent isn't available on this Mac. (codex not found)")
    }

    @Test func accountInUseHasItsOwnText() {
        #expect(UserMessage.text(for: ProtocolError(code: .accountInUse, message: "2 sessions use this account"))
            == "Sessions still use this account. (2 sessions use this account)")
    }

    @Test func worktreeMissingSaysWhyItCantBeRestoredOnce() {
        let text = UserMessage.text(for: ProtocolError(code: .worktreeMissing, message: "fix's worktree was removed, so it can't be restored."))
        #expect(text == "This session's worktree was removed, so it can't be restored. Start a new session instead.")
    }

    @Test func permissionDeniedSaysItOnce() {
        let text = UserMessage.text(for: ProtocolError(code: .permissionDenied, message: "Percolator can't read /Users/me/Desktop."))
        #expect(text == "Percolator isn't allowed to read that folder.")
    }

    @Test func aFolderPermissionDenialSaysWhereToAllowIt() {
        let denied = ProtocolError(code: .permissionDenied, message: "macOS needs permission for Percolator to open this folder.")
        #expect(UserMessage.folderText(for: denied, hostName: "Studio") == """
            macOS needs permission on Studio for Percolator to open this folder. Allow it there, or give Percolator Full \
            Disk Access in System Settings > Privacy & Security.
            """)
    }

    @Test func aFolderListingTimeoutReadsAsTheDaemonsSentence() {
        let timeout = ProtocolError(code: .internalError, message: "Listing the folder took too long. Try again.")
        #expect(UserMessage.folderText(for: timeout, hostName: "This Mac") == "Listing the folder took too long. Try again.")
        #expect(UserMessage.folderText(for: ProtocolError(code: .internalError, message: ""), hostName: "This Mac")
            == "The daemon hit an internal error.")
        #expect(UserMessage.folderText(for: ProtocolError(code: .notFound, message: "No such folder: /x"), hostName: "This Mac")
            == "The daemon could not find it. (No such folder: /x)")
    }

    @Test func previewUnavailableHasItsOwnText() {
        #expect(UserMessage.text(for: ProtocolError(code: .previewUnavailable, message: "")) == "No preview is available for that link.")
        #expect(UserMessage.text(for: ProtocolError(code: .previewUnavailable, message: "gh exited 1"))
            == "No preview is available for that link. (gh exited 1)")
    }

    @Test func forkPointNotFoundHasItsOwnText() {
        #expect(UserMessage.text(for: ProtocolError(code: .forkPointNotFound, message: ""))
            == "That reply can't be forked: its turn isn't finished or it isn't in the saved conversation.")
    }
}
