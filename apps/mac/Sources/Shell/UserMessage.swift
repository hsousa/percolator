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
        switch error.code {
        case .invalidRequest: return String(localized: "The daemon rejected the request.") + detail
        case .notFound: return String(localized: "The daemon could not find it.") + detail
        case .gitFailed: return String(localized: "Git failed.") + detail
        case .workspaceDirty: return String(localized: "The worktree has uncommitted changes.") + detail
        case .versionMismatch: return String(localized: "The daemon runs a different version of Percolator.") + detail
        case .internalError: return String(localized: "The daemon hit an internal error.") + detail
        case .sessionBusy: return String(localized: "The session is busy.") + detail
        case .launchFailed: return String(localized: "The process could not be started.") + detail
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
