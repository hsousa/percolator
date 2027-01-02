import Foundation
import PercolatorClient
import PercolatorProtocol

/// Human-readable text for an error shown in an alert (never the `Error` debug dump).
public enum ErrorMessage {
    /// The project editor's state, its failures in these words (#1583).
    @MainActor public static func editorFlow() -> IconPickerFlow { IconPickerFlow { text(for: $0) } }

    /// What the demo host's refusal reads as (#485), localized; the alert that offers pairing matches on it.
    public static var demoRefusalText: String { String(localized: "Pair a host to do this.", bundle: #bundle) }

    public static func text(for error: any Error) -> String {
        if let error = error as? ProtocolError { return text(for: error) }
        if let error = error as? ClientError { return text(for: error) }
        if let error = error as? HostRegistryError { return text(for: error) }
        if let error = error as? HostsStoreError { return text(for: error) }
        return error.localizedDescription
    }

    /// A failed folder listing (Add Project) on the host named `hostName`: `permissionDenied` (a macOS privacy denial,
    /// or a privacy prompt left unanswered on that host's screen) says where to allow it; `internalError` shows the
    /// daemon's own sentence (the listing timeout, "Couldn't list …"), which reads better than the generic summary;
    /// anything else as `text(for:)`.
    public static func folderText(for error: any Error, hostName: String) -> String {
        if let error = error as? ProtocolError {
            if error.code == .permissionDenied {
                return String(localized: """
                    macOS needs permission on \(hostName) for Percolator to open this folder. Allow it there, or give \
                    Percolator Full Disk Access in System Settings > Privacy & Security.
                    """, bundle: #bundle)
            }
            if error.code == .internalError, !error.message.isEmpty { return error.message }
        }
        return text(for: error)
    }

    private static func text(for error: ProtocolError) -> String {
        // The demo host's refusal (#485) is already worded for the person.
        if error.isDemoRefusal { return demoRefusalText }
        // The daemon's message names the branch and the rule it breaks; the fixed text is the fallback.
        if error.code == .invalidBranchName, !error.message.isEmpty { return error.message }
        // The daemon's message says the same thing as the fixed text: never both.
        if error.code == .worktreeMissing || error.code == .permissionDenied || error.code == .personRequired || error.code == .pairingPaused {
            return summary(for: error.code)
        }
        let detail = error.message.isEmpty ? "" : " (\(error.message))"
        return summary(for: error.code) + detail
    }

    // Exhaustive, so a new code can't ship without its own text. One case per code is a lookup, not branching.
    private static func summary(for code: ProtocolError.Code) -> String {
        switch code {
        case .invalidRequest: String(localized: "The daemon rejected the request.", bundle: #bundle)
        case .notFound: String(localized: "The daemon could not find it.", bundle: #bundle)
        case .gitFailed: String(localized: "Git failed.", bundle: #bundle)
        case .workspaceDirty: String(localized: "The worktree has uncommitted changes.", bundle: #bundle)
        case .branchUnmerged: String(localized: "The branch has commits that aren't merged.", bundle: #bundle)
        case .versionMismatch: String(localized: "The daemon runs a different version of Percolator.", bundle: #bundle)
        case .unsupported: String(localized: "The host's Percolator is too old for this. Update it there.", bundle: #bundle)
        case .fileExists: String(localized: "A file with that name already exists.", bundle: #bundle)
        case .internalError: String(localized: "The daemon hit an internal error.", bundle: #bundle)
        case .sessionBusy: String(localized: "The session is busy.", bundle: #bundle)
        case .workRunning: String(localized: "Work is still running in the session.", bundle: #bundle)
        case .hasChildren: String(localized: "The session has child sessions that haven't finished.", bundle: #bundle)
        case .childrenWouldLoseWork: String(localized: "Archiving the child sessions would lose their work.", bundle: #bundle)
        case .sessionQueued: String(localized: "The session has work in the merge queue.", bundle: #bundle)
        case .panelNotFound: String(localized: "That panel isn't defined for this session any more.", bundle: #bundle)
        case .panelUntrusted: String(localized: "That panel needs your approval before it runs.", bundle: #bundle)
        case .gitIdentityMissing: String(localized: "Git has no name and email for commits on that Mac.", bundle: #bundle)
        case .panelActionGone: String(localized: "That panel action isn't there any more.", bundle: #bundle)
        case .reportUnconfirmed: String(localized: "The session still has work left to finish.", bundle: #bundle)
        case .launchFailed: String(localized: "The process could not be started.", bundle: #bundle)
        case .notAGitRepo: String(localized: "This project isn't a git repository.", bundle: #bundle)
        case .turnActive: String(localized: "The agent is working.", bundle: #bundle)
        case .invalidTint: String(localized: "That isn't a valid colour.", bundle: #bundle)
        case .configFileInvalid: String(localized: "A settings file can't be edited.", bundle: #bundle)
        case .accountLocked: String(localized: "The session's account can't change once it has a conversation.", bundle: #bundle)
        case .accountUnavailable: String(localized: "The session's Claude account isn't available.", bundle: #bundle)
        case .accountExists: String(localized: "An account with that name already exists.", bundle: #bundle)
        case .accountInUse: String(localized: "Sessions still use this account.", bundle: #bundle)
        case .pairingBusy: String(localized: "Another device is already pairing.", bundle: #bundle)
        case .notPaired: String(localized: "This device isn't paired with the Mac.", bundle: #bundle)
        case .invitationInvalid: String(localized: "That pairing invitation isn't valid.", bundle: #bundle)
        case .invitationExpired: String(localized: "That pairing invitation has expired.", bundle: #bundle)
        case .invitationUsed: String(localized: "That pairing invitation was already used.", bundle: #bundle)
        case .remoteUnavailable: String(localized: "Remote access isn't available on this Mac.", bundle: #bundle)
        case .invalidBranchName: String(localized: "That isn't a valid branch name.", bundle: #bundle)
        case .branchExists: String(localized: "A branch with that name already exists.", bundle: #bundle)
        case .branchCheckedOut: String(localized: "That branch is already checked out in another worktree.", bundle: #bundle)
        case .providerUnavailable: String(localized: "That agent isn't available on this Mac.", bundle: #bundle)
        case .worktreeMissing:
            String(localized: "This session's worktree was removed, so it can't be restored. Start a new session instead.", bundle: #bundle)
        case .permissionDenied: String(localized: "Percolator isn't allowed to read that folder.", bundle: #bundle)
        case .previewUnavailable: String(localized: "No preview is available for that link.", bundle: #bundle)
        case .outsideWorkspace: String(localized: "That path is outside the session's folder.", bundle: #bundle)
        case .notSubscribed: String(localized: "This session isn't connected yet. Try again.", bundle: #bundle)
        case .forkPointNotFound: String(localized: "That reply can't be forked: its turn isn't finished or it isn't in the saved conversation.", bundle: #bundle)
        case .conversationUnavailable: String(localized: "That reply can't be forked: the agent no longer keeps its own copy of this conversation. Its history stays readable here.", bundle: #bundle)
        case .attachmentTooLarge: String(localized: "That attachment is too large.", bundle: #bundle)
        case .attachmentNotFound: String(localized: "That attachment is no longer available.", bundle: #bundle)
        case .simulatorUnavailable: String(localized: "The iOS Simulator isn't available on that host.", bundle: #bundle)
        case .workerFuse: String(localized: "The simulator worker stopped after crashing twice.", bundle: #bundle)
        case .simulatorNotAttached: String(localized: "The simulator isn't attached here any more. Open it again.", bundle: #bundle)
        case .browserUnavailable: String(localized: "The browser isn't available on that host.", bundle: #bundle)
        case .browserTaken: String(localized: "The person took control of this browser tab. Read the page again, then retry.", bundle: #bundle)
        case .browserHeld: String(localized: "The person holds this browser tab. It can be read, but not used until they hand it back.", bundle: #bundle)
        case .siteDenied, .approvalRequired: String(localized: "That site can't be used.", bundle: #bundle)
        case .conversationStarted:
            String(localized: "This conversation has started, so it can't move to another provider. Start a new session instead.", bundle: #bundle)
        case .fileTooLarge: String(localized: "That file is too large to preview.", bundle: #bundle)
        case .personRequired: PersonVerification.refusal  // #561: in an app it means this window isn't verified as the person
        case .personDenied: String(localized: "That wasn't approved.", bundle: #bundle)
        case .pairingPaused: String(localized: "This Mac paused pairing from this network for a few minutes.", bundle: #bundle)
        case .pushRelayNotAllowed: String(localized: "This Mac doesn't send notifications through that relay.", bundle: #bundle)
        }
    }

    /// The daemon's refusal to remove an account that sessions still pin (`accountInUse`, e.g. "2 sessions use this
    /// account"): its message, for a second confirmation that removes it anyway. Nil for any other error.
    public static func pinnedAccountRefusal(_ error: any Error) -> String? {
        guard let error = error as? ProtocolError, error.code == .accountInUse else { return nil }
        return error.message
    }

    private static func text(for error: HostRegistryError) -> String {
        switch error {
        case .invalidURL: String(localized: "Use a ws:// or wss:// URL without a user name, query or fragment.", bundle: #bundle)
        case .invalidName: String(localized: "Enter a name without control characters.", bundle: #bundle)
        case .duplicateURL: String(localized: "A host with that URL is already added.", bundle: #bundle)
        case .unknownHost: String(localized: "That host is no longer known.", bundle: #bundle)
        case .invalidKey: String(localized: "That isn't a valid host key.", bundle: #bundle)
        case .alreadyPinned: String(localized: "That host's key is already trusted.", bundle: #bundle)
        case .invalidHeader: String(localized: "A header name or value isn't valid.", bundle: #bundle)
        case .missingSecret: String(localized: "The host's header secrets are missing from the Keychain.", bundle: #bundle)
        case .readOnly:
            String(localized: "The hosts file is from a newer Percolator or can't be read, so nothing can be saved.", bundle: #bundle)
        }
    }

    private static func text(for error: HostsStoreError) -> String {
        switch error {
        case .noChangedHostKey: String(localized: "The host's key hasn't changed.", bundle: #bundle)
        }
    }

    private static func text(for error: ClientError) -> String {
        switch error {
        case .connectionClosed: String(localized: "The connection to the daemon was lost.", bundle: #bundle)
        case .unexpectedResponse: String(localized: "The daemon sent an unexpected response.", bundle: #bundle)
        case .eventBufferOverflow: String(localized: "The app fell behind the daemon.", bundle: #bundle)
        case .notSubscribed: String(localized: "The terminal is not connected.", bundle: #bundle)
        case .inputBackpressure: String(localized: "The daemon is not keeping up with input.", bundle: #bundle)
        }
    }
}
