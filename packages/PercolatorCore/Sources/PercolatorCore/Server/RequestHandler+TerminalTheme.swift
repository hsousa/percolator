import Foundation
import PercolatorProtocol

/// `terminal.theme` (#1385, ADR 0049): the appearance a client shows a session's terminals in, which the daemon's
/// mirrors report to programs. Tools denied (not in `allows`): it is the person's appearance.
extension RequestHandler {
    func terminalTheme(_ params: TerminalThemeParams) async throws -> Response {
        guard let session = await store.session(params.sessionID) else {
            throw ProtocolError(code: .notFound, message: "No such session")
        }
        // An archived session has no terminals; its theme would only linger.
        if session.status != .archived { await terminals.setTheme(params) }
        return .accepted
    }
}
