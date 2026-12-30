import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ErrorMessageTests {
    @Test func accountErrorsHaveTheirOwnTextAndKeepTheDaemonsDetail() {
        let locked = ErrorMessage.text(for: ProtocolError(code: .accountLocked, message: "main already has a conversation"))
        #expect(locked.hasPrefix("The session's account can't change"))
        #expect(locked.hasSuffix("(main already has a conversation)"))
        #expect(ErrorMessage.text(for: ProtocolError(code: .accountUnavailable, message: "")) == "The session's Claude account isn't available.")
        #expect(ErrorMessage.text(for: ProtocolError(code: .accountExists, message: "")) == "An account with that name already exists.")
    }

    @Test func anInvalidSettingsFileHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .configFileInvalid, message: "")) == "A settings file can't be edited.")
        let named = ErrorMessage.text(for: ProtocolError(code: .configFileInvalid, message: ".percolator.json isn't valid JSON5: bad"))
        #expect(named.hasPrefix("A settings file can't be edited."))
    }

    @Test func onlyThePinnedRefusalAsksToRemoveAnyway() {
        #expect(ErrorMessage.pinnedAccountRefusal(ProtocolError(code: .accountInUse, message: "2 sessions use this account")) == "2 sessions use this account")
        #expect(ErrorMessage.pinnedAccountRefusal(ProtocolError(code: .accountInUse, message: "1 session uses this account")) == "1 session uses this account")
        // Detected by the code, never by the daemon's wording.
        #expect(ErrorMessage.pinnedAccountRefusal(ProtocolError(code: .invalidRequest, message: "2 sessions use this account")) == nil)
        #expect(ErrorMessage.pinnedAccountRefusal(ProtocolError(code: .notFound, message: "No account work.")) == nil)
    }

    /// #1120: only an agent's tool meets it, but an app showing it still says what it means.
    @Test func anUnconfirmedReportHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .reportUnconfirmed, message: "")) == "The session still has work left to finish.")
    }

    /// ADR 0036: a request the host predates (a missed gate, or a client refusing to send it).
    @Test func anUnsupportedRequestSaysToUpdateTheHost() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .unsupported, message: "")).hasPrefix(
            "The host's Percolator is too old for this. Update it there."))
    }

    @Test func hostErrorsHaveTheirOwnText() {
        #expect(ErrorMessage.text(for: HostRegistryError.duplicateURL) == "A host with that URL is already added.")
        #expect(ErrorMessage.text(for: HostRegistryError.invalidHeader) == "A header name or value isn't valid.")
        #expect(ErrorMessage.text(for: HostsStoreError.noChangedHostKey) == "The host's key hasn't changed.")
    }

    @Test func invalidBranchNameShowsTheDaemonsReasonOrTheFallback() {
        let reason = "Invalid branch name \"a..b\": A branch name can't contain \"..\"."
        #expect(ErrorMessage.text(for: ProtocolError(code: .invalidBranchName, message: reason)) == reason)
        #expect(ErrorMessage.text(for: ProtocolError(code: .invalidBranchName, message: "")) == "That isn't a valid branch name.")
    }

    @Test func branchCodesHaveTheirOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .branchExists, message: "")) == "A branch with that name already exists.")
        #expect(ErrorMessage.text(for: ProtocolError(code: .branchCheckedOut, message: "in /w"))
            == "That branch is already checked out in another worktree. (in /w)")
    }

    @Test func browserHeldSaysThePersonHoldsTheTab() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .browserHeld, message: ""))
            == "The person holds this browser tab. It can be read, but not used until they hand it back.")
    }

    /// Only an agent's request gets `browserTaken` (#319): the text names the person, never "you".
    @Test func browserTakenSaysThePersonTookTheTab() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .browserTaken, message: ""))
            == "The person took control of this browser tab. Read the page again, then retry.")
    }

    @Test func providerUnavailableNamesTheReason() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .providerUnavailable, message: "codex not found"))
            == "That agent isn't available on this Mac. (codex not found)")
    }

    @Test func accountInUseHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .accountInUse, message: "2 sessions use this account"))
            == "Sessions still use this account. (2 sessions use this account)")
    }

    @Test func worktreeMissingSaysWhyItCantBeRestoredOnce() {
        let text = ErrorMessage.text(for: ProtocolError(code: .worktreeMissing, message: "fix's worktree was removed, so it can't be restored."))
        #expect(text == "This session's worktree was removed, so it can't be restored. Start a new session instead.")
    }

    @Test func permissionDeniedSaysItOnce() {
        let text = ErrorMessage.text(for: ProtocolError(code: .permissionDenied, message: "Percolator can't read /Users/me/Desktop."))
        #expect(text == "Percolator isn't allowed to read that folder.")
    }

    @Test func aFolderPermissionDenialSaysWhereToAllowIt() {
        let denied = ProtocolError(code: .permissionDenied, message: "macOS needs permission for Percolator to open this folder.")
        #expect(ErrorMessage.folderText(for: denied, hostName: "Studio") == """
            macOS needs permission on Studio for Percolator to open this folder. Allow it there, or give Percolator Full \
            Disk Access in System Settings > Privacy & Security.
            """)
    }

    @Test func aFolderListingTimeoutReadsAsTheDaemonsSentence() {
        let timeout = ProtocolError(code: .internalError, message: "Listing the folder took too long. Try again.")
        #expect(ErrorMessage.folderText(for: timeout, hostName: "This Mac") == "Listing the folder took too long. Try again.")
        #expect(ErrorMessage.folderText(for: ProtocolError(code: .internalError, message: ""), hostName: "This Mac")
            == "The daemon hit an internal error.")
        #expect(ErrorMessage.folderText(for: ProtocolError(code: .notFound, message: "No such folder: /x"), hostName: "This Mac")
            == "The daemon could not find it. (No such folder: /x)")
    }

    @Test func previewUnavailableHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .previewUnavailable, message: "")) == "No preview is available for that link.")
        #expect(ErrorMessage.text(for: ProtocolError(code: .previewUnavailable, message: "gh exited 1"))
            == "No preview is available for that link. (gh exited 1)")
    }

    @Test func forkPointNotFoundHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .forkPointNotFound, message: ""))
            == "That reply can't be forked: its turn isn't finished or it isn't in the saved conversation.")
    }

    @Test func conversationUnavailableHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .conversationUnavailable, message: ""))
            == "That reply can't be forked: the agent no longer keeps its own copy of this conversation. Its history stays readable here.")
    }

    @Test func fileTooLargeHasItsOwnText() {
        #expect(ErrorMessage.text(for: ProtocolError(code: .fileTooLarge, message: "")) == "That file is too large to preview.")
    }

    @Test func personCodesHaveTheirOwnText() {
        // #561: in an app, `personRequired` means its window isn't verified as the person; the daemon's sentence adds nothing.
        #expect(ErrorMessage.text(for: ProtocolError(code: .personRequired, message: "")) == PersonVerification.refusal)
        #expect(ErrorMessage.text(for: ProtocolError(code: .personRequired, message: "Only the person can answer this")) == PersonVerification.refusal)
        #expect(ErrorMessage.text(for: ProtocolError(code: .personDenied, message: "")) == "That wasn't approved.")
    }

    /// #524: the daemon's sentence says the same thing as the fixed text: shown once.
    @Test func pairingPausedHasItsOwnText() {
        let text = "This Mac paused pairing from this network for a few minutes."
        #expect(ErrorMessage.text(for: ProtocolError(code: .pairingPaused, message: "")) == text)
        #expect(ErrorMessage.text(for: ProtocolError(code: .pairingPaused, message: text)) == text)
    }

    /// #1125: the fixed text, then the daemon's naming the relay and `push.relays`.
    @Test func pushRelayNotAllowedNamesTheRelay() {
        let error = ProtocolError(code: .pushRelayNotAllowed, message: "This host doesn't push through https://r.example.")
        #expect(ErrorMessage.text(for: error) == "This Mac doesn't send notifications through that relay. (This host doesn't push through https://r.example.)")
    }
}
