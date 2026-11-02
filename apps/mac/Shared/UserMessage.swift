import Foundation
import PercolatorClient
import PercolatorProtocol

/// Human-readable text for an error shown in an alert (never the `Error` debug dump).
enum UserMessage {
    static func text(for error: any Error) -> String {
        if let error = error as? ProtocolError { return text(for: error) }
        if let error = error as? ClientError { return text(for: error) }
        if let error = error as? HostRegistryError { return text(for: error) }
        if let error = error as? HostsStoreError { return text(for: error) }
        return error.localizedDescription
    }

    private static func text(for error: ProtocolError) -> String {
        // The daemon's message names the branch and the rule it breaks; the fixed text is the fallback.
        if error.code == .invalidBranchName, !error.message.isEmpty { return error.message }
        // The daemon's message says the same thing as the fixed text: never both.
        if error.code == .worktreeMissing { return summary(for: error.code) }
        let detail = error.message.isEmpty ? "" : " (\(error.message))"
        return summary(for: error.code) + detail
    }

    // Exhaustive, so a new code can't ship without its own text. One case per code is a lookup, not branching.
    private static func summary(for code: ProtocolError.Code) -> String {
        switch code {
        case .invalidRequest: String(localized: "The daemon rejected the request.")
        case .notFound: String(localized: "The daemon could not find it.")
        case .gitFailed: String(localized: "Git failed.")
        case .workspaceDirty: String(localized: "The worktree has uncommitted changes.")
        case .versionMismatch: String(localized: "The daemon runs a different version of Percolator.")
        case .internalError: String(localized: "The daemon hit an internal error.")
        case .sessionBusy: String(localized: "The session is busy.")
        case .launchFailed: String(localized: "The process could not be started.")
        case .notAGitRepo: String(localized: "This project isn't a git repository.")
        case .turnActive: String(localized: "The agent is working.")
        case .inTerminal: String(localized: "The agent's conversation is open in a terminal.")
        case .invalidTint: String(localized: "That isn't a valid colour.")
        case .accountLocked: String(localized: "The session's account can't change once it has a conversation.")
        case .accountUnavailable: String(localized: "The session's Claude account isn't available.")
        case .accountExists: String(localized: "An account with that name already exists.")
        case .accountInUse: String(localized: "Sessions still use this account.")
        case .pairingBusy: String(localized: "Another device is already pairing.")
        case .notPaired: String(localized: "This device isn't paired with the Mac.")
        case .invitationInvalid: String(localized: "That pairing invitation isn't valid.")
        case .invitationExpired: String(localized: "That pairing invitation has expired.")
        case .invitationUsed: String(localized: "That pairing invitation was already used.")
        case .remoteUnavailable: String(localized: "Remote access isn't available on this Mac.")
        case .invalidBranchName: String(localized: "That isn't a valid branch name.")
        case .branchExists: String(localized: "A branch with that name already exists.")
        case .branchCheckedOut: String(localized: "That branch is already checked out in another worktree.")
        case .providerUnavailable: String(localized: "That agent isn't available on this Mac.")
        case .worktreeMissing:
            String(localized: "This session's worktree was removed, so it can't be restored. Start a new session instead.")
        }
    }

    /// The daemon's refusal to remove an account that sessions still pin (`accountInUse`, e.g. "2 sessions use this
    /// account"): its message, for a second confirmation that removes it anyway. Nil for any other error.
    static func pinnedAccountRefusal(_ error: any Error) -> String? {
        guard let error = error as? ProtocolError, error.code == .accountInUse else { return nil }
        return error.message
    }

    private static func text(for error: HostRegistryError) -> String {
        switch error {
        case .invalidURL: String(localized: "Use a ws:// or wss:// URL without a user name, query or fragment.")
        case .invalidName: String(localized: "Enter a name without control characters.")
        case .duplicateURL: String(localized: "A host with that URL is already added.")
        case .unknownHost: String(localized: "That host is no longer known.")
        case .invalidKey: String(localized: "That isn't a valid host key.")
        case .alreadyPinned: String(localized: "That host's key is already trusted.")
        case .invalidHeader: String(localized: "A header name or value isn't valid.")
        case .missingSecret: String(localized: "The host's header secrets are missing from the Keychain.")
        case .readOnly:
            String(localized: "The hosts file is from a newer Percolator or can't be read, so nothing can be saved.")
        }
    }

    private static func text(for error: HostsStoreError) -> String {
        switch error {
        case .noChangedHostKey: String(localized: "The host's key hasn't changed.")
        }
    }

    private static func text(for error: ClientError) -> String {
        switch error {
        case .connectionClosed: String(localized: "The connection to the daemon was lost.")
        case .unexpectedResponse: String(localized: "The daemon sent an unexpected response.")
        case .eventBufferOverflow: String(localized: "The app fell behind the daemon.")
        case .notSubscribed: String(localized: "The terminal is not connected.")
        case .inputBackpressure: String(localized: "The daemon is not keeping up with input.")
        }
    }
}
