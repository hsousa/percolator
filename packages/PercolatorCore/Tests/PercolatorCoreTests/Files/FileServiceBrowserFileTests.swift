import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// ADR 0022 (#929): `browser.open` `path` names a local file the browser tab shows as a `file://` page. Any file the host's
/// user can read (no ADR 0004 scope); a workspace-relative path stays confined to the workspace.
@Suite(.timeLimit(.minutes(1))) struct FileServiceBrowserFileTests {
    typealias Rig = FileServicePreviewTests.Rig

    private func refusal(_ body: () async throws -> some Any) async -> ProtocolError? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error as? ProtocolError ?? ProtocolError(code: .internalError, message: "\(error)")
        }
    }

    @Test func anAbsolutePathOutsideTheWorkspaceNobodyTouchedOpensAsAFileURL() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let folder = rig.outside.url.appending(path: "mock dir")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "index.html")
        try Data("<p>hi</p>".utf8).write(to: file)
        let url = try await rig.service.browserFileURL(rig.session.id, path: file.path(percentEncoded: false))
        #expect(url == URL(filePath: file.path(percentEncoded: false)).absoluteString)
        #expect(url.hasPrefix("file:///"))
        #expect(url.hasSuffix("/mock%20dir/index.html"))
    }

    @Test func aHomeRelativePathExpandsTheHome() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        _ = try rig.write("page.html")
        let url = try await rig.service.browserFileURL(rig.session.id, path: "~/page.html")
        #expect(url == URL(filePath: rig.outside.url.appending(path: "page.html").path(percentEncoded: false)).absoluteString)
    }

    @Test func aRelativePathIsInTheWorkspaceAndCannotLeaveIt() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let site = rig.f.repo.appending(path: "site")
        try FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try Data("<p>x</p>".utf8).write(to: site.appending(path: "index.html"))
        let url = try await rig.service.browserFileURL(rig.session.id, path: "site/index.html")
        #expect(url.hasPrefix("file:///"))
        #expect(url.hasSuffix("/site/index.html"))
        #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: "../index.html") }?.code == .outsideWorkspace)
    }

    @Test func aMissingPathAFolderAndAMalformedPathAreRefused() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let missing = rig.outside.url.appending(path: "gone.html").path(percentEncoded: false)
        #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: missing) }?.code == .notFound)
        let folder = rig.outside.url.path(percentEncoded: false)
        #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: folder) }?.code == .invalidRequest)
        for bad in ["", "a\0b"] {
            #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: bad) }?.code == .invalidRequest, "\(bad)")
        }
    }

    @Test func anUnreadableFolderIsAPermissionDenialAndAnOverlongNameAnInternalError() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let locked = rig.outside.url.appending(path: "locked")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data("<p>x</p>".utf8).write(to: locked.appending(path: "page.html"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path(percentEncoded: false)) }
        let inside = locked.appending(path: "page.html").path(percentEncoded: false)
        #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: inside) }?.code == .permissionDenied)
        let overlong = "/" + String(repeating: "a", count: 300) + ".html"
        let long = await refusal { try await rig.service.browserFileURL(rig.session.id, path: overlong) }
        #expect(long?.code == .internalError)
        #expect(long?.message.hasPrefix("Can't open /aaa") == true, "\(long?.message ?? "")")
    }

    /// A `FilesServing` without local files (test doubles) refuses.
    @Test func aFilesServiceWithoutLocalFilesRefuses() async {
        let session = SessionID(host: HostID(rawValue: "h"), local: "s")
        #expect(await refusal { try await HeldFiles().browserFileURL(session, path: "/tmp/a.html") }?.code == .invalidRequest)
    }

    @Test func anArchivedSessionOpensNothing() async throws {
        let rig = try await Rig.make()
        defer { rig.remove() }
        let file = try rig.write("page.html")
        _ = try await rig.f.manager.archiveSession(SessionArchiveParams(sessionID: rig.session.id, removeWorktree: false, force: true))
        #expect(await refusal { try await rig.service.browserFileURL(rig.session.id, path: file.path(percentEncoded: false)) }?.code == .invalidRequest)
    }
}
