import Foundation
import PercolatorClient
import PercolatorProtocol

/// `POST /daemons/<id>/file` body (#1173): a file of one of the fixture's repos, read on this Mac as the daemon left it
/// (an iOS UI test checks that an edit made on the phone reached the disk).
public struct FixtureFileRead: Codable, Equatable, Sendable {
    /// A repo the fixture made (`FixtureSpec.project`, a group project or a folder).
    public var project: String
    /// Relative to the repo; never absolute, never `..`.
    public var path: String

    public init(project: String, path: String) {
        self.project = project
        self.path = path
    }

    /// Why it can't be read, nil when it can.
    var problem: String? {
        guard !project.isEmpty, !project.contains("/"), project != "..", project != "." else { return "project: a repo name" }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !parts.contains(where: { $0 == ".." || $0.isEmpty }) else {
            return "path: relative, inside the repo"
        }
        return nil
    }
}

/// The file's text (UTF-8).
public struct FixtureFileContent: Codable, Equatable, Sendable {
    public var text: String

    public init(text: String) {
        self.text = text
    }
}

extension FixtureDaemon {
    /// The repo file's text now; throws when it is missing or not UTF-8.
    func readFile(_ read: FixtureFileRead) throws -> FixtureFileContent {
        let url = home.appending(path: "repos/\(read.project)/\(read.path)")
        guard let text = String(data: try Data(contentsOf: url), encoding: .utf8) else {
            throw FixtureError.unexpectedResponse("\(read.path) is not UTF-8")
        }
        return FixtureFileContent(text: text)
    }
}

/// `POST /daemons/<id>/preview-open` body (#1173): `path`'s preview tab in `session` (`preview.open`, the daemon's
/// region), as a plain local client: the app's tab arrives with the layout (an iPhone shows the palette only from the
/// sessions list, outside the session).
public struct FixturePreviewOpen: Codable, Equatable, Sendable {
    /// Host-qualified (`host:local`), as `FixtureInfo.sessions`.
    public var session: String
    /// As `files.read` takes it (relative to the session's workspace).
    public var path: String

    public init(session: String, path: String) {
        self.session = session
        self.path = path
    }

    /// Why it can't be opened, nil when it can.
    var problem: String? {
        guard SessionID(string: session) != nil else { return "session: a host-qualified id (host:local)" }
        guard !path.isEmpty else { return "path: required" }
        return nil
    }
}

/// `POST /daemons/<id>/browser-open` body (#1647): a browser tab at `url` in `session` (`browser.open`), as a plain local
/// client. The fixture has no browser host: the tab has its address and never a picture.
public struct FixtureBrowserOpen: Codable, Equatable, Sendable {
    /// Host-qualified (`host:local`), as `FixtureInfo.sessions`.
    public var session: String
    public var url: String
    /// #1681: the person holds the tab (`browser.setHeld`), as after Take Over.
    public var held: Bool?

    public init(session: String, url: String, held: Bool? = nil) {
        self.session = session
        self.url = url
        self.held = held
    }

    /// Why it can't be opened, nil when it can.
    var problem: String? {
        guard SessionID(string: session) != nil else { return "session: a host-qualified id (host:local)" }
        guard !url.isEmpty else { return "url: required" }
        return nil
    }
}

extension FixtureDaemon {
    /// Asks the daemon to restart once its agents are idle, holding new prompts (`daemon.shutdown`, #1248); returns once
    /// it answered. A fixture daemon has no launchd: it exits once idle.
    func restartWhenIdle() async throws {
        try await withClient { client in
            let params = DaemonShutdownParams(restart: true, whenIdle: true, holdNewWork: true)
            guard case .accepted = try await client.request(.daemonShutdown(params)) else {
                throw FixtureError.unexpectedResponse("daemon.shutdown")
            }
        }
    }

    /// Opens the browser tab; returns once the daemon answered.
    func openBrowser(_ open: FixtureBrowserOpen) async throws {
        guard let id = SessionID(string: open.session) else { throw FixtureError.unexpectedResponse("session \(open.session)") }
        try await withClient { client in
            guard case .browserTab(let tab) = try await client.request(.browserOpen(BrowserOpenParams(sessionID: id, url: open.url)))
            else { throw FixtureError.unexpectedResponse("browser.open \(open.url)") }
            guard open.held == true else { return }
            guard case .accepted = try await client.request(.browserSetHeld(BrowserSetHeldParams(tabID: tab, held: true)))
            else { throw FixtureError.unexpectedResponse("browser.setHeld \(tab)") }
        }
    }

    /// Opens the preview tab; returns once the daemon answered.
    func openPreview(_ open: FixturePreviewOpen) async throws {
        guard let id = SessionID(string: open.session) else { throw FixtureError.unexpectedResponse("session \(open.session)") }
        try await withClient { client in
            guard case .previewTab = try await client.request(.previewOpen(PreviewOpenParams(sessionID: id, path: open.path, region: nil)))
            else { throw FixtureError.unexpectedResponse("preview.open \(open.path)") }
        }
    }
}
