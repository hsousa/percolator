import Foundation
import PercolatorProtocol

extension RequestHandler {
    /// `browser.open`/`browser.navigate` `path` (ADR 0022; #929 open, #931 navigate): a local file's `file://` URL, the same
    /// for agents and the person on any client. `path` with a `url` is refused; the file is resolved against `session`
    /// (relative paths, `~/` = the daemon's home) and must exist and be a regular file.
    func browserFileURL(path: String, url: String, session: SessionID) async throws -> String {
        guard url.isEmpty else { throw ProtocolError(code: .invalidRequest, message: "Give a browser tab a url or a path, not both") }
        guard let files else { throw ProtocolError(code: .invalidRequest, message: "Local files aren't available") }
        return try await files.browserFileURL(session, path: path)
    }

    /// `params` with a `path` resolved into its `file://` `url` (#931); unchanged without one. An unknown tab is `notFound`.
    func resolvingPath(_ params: BrowserNavigateParams) async throws -> BrowserNavigateParams {
        guard let path = params.path else { return params }
        guard let session = await store.session(containingBrowserTab: params.tabID) else {
            throw ProtocolError(code: .notFound, message: "No such browser tab")
        }
        var resolved = params
        resolved.url = try await browserFileURL(path: path, url: params.url, session: session.id)
        resolved.path = nil
        return resolved
    }
}
