import Foundation
import PercolatorClient
import PercolatorProtocol

/// Human-readable text for an error shown in an alert (never the `Error` debug dump).
enum UserMessage {
    static func text(for error: any Error) -> String {
        if let error = error as? ProtocolError { return text(for: error) }
        if let error = error as? ClientError { return text(for: error) }
        return error.localizedDescription
    }

    private static func text(for error: ProtocolError) -> String {
        let detail = error.message.isEmpty ? "" : " (\(error.message))"
        return summary(for: error.code) + detail
    }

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
        case .notAGitRepo, .turnActive, .inTerminal, .invalidTint: handOffSummary(for: code)
        }
    }

    private static func handOffSummary(for code: ProtocolError.Code) -> String {
        switch code {
        case .notAGitRepo: String(localized: "This project isn't a git repository.")
        case .turnActive: String(localized: "The agent is working.")
        case .inTerminal: String(localized: "The agent's conversation is open in a terminal.")
        default: String(localized: "That isn't a valid colour.")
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
