import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #931 (ADR 0022): `browser.navigate` `path` (the address bar's local file) navigates the tab to that file's `file://`
/// page: absolute or `~/` (the daemon's home), checked to exist and be a file; refusals never reach the host.
@Suite(.timeLimit(.minutes(1))) struct BrowserNavigatePathTests {
    typealias Rig = BrowserRequestRoutingTests.Rig

    private func withRig(files: Bool = true, _ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make(files: files)
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    private func expectFailure(_ code: ProtocolError.Code, _ response: Response, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case .failure(let error) = response else {
            Issue.record("expected \(code), got \(response)", sourceLocation: sourceLocation)
            return
        }
        #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
    }

    private func page(_ name: String, in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: name)
        try Data("<p>mock</p>".utf8).write(to: url)
        return url
    }

    private func navigate(_ rig: Rig, path: String, url: String = "") -> Request {
        .browserNavigate(BrowserNavigateParams(tabID: rig.tab, url: url, path: path))
    }

    @Test func anAbsolutePathNavigatesThePersonsTabToItsFilePage() async throws {
        try await withRig { rig in
            let file = try page("index.html", in: rig.f.temp.url.appending(path: "My Site", directoryHint: .isDirectory))
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            #expect(await rig.person(navigate(rig, path: file.path(percentEncoded: false))) == .accepted)
            let expected = URL(filePath: file.path(percentEncoded: false)).absoluteString
            #expect(expected.hasPrefix("file:///") && expected.contains("My%20Site"))
            #expect(rig.fake.requests(op: BrowserHostOp.nav).first?.args == ["url": expected, "origin": "person"])
        }
    }

    @Test func aTildePathIsTheDaemonsHome() async throws {
        try await withRig { rig in
            let file = try page("a.html", in: rig.f.temp.url.appending(path: "site", directoryHint: .isDirectory))
            #expect(await rig.person(.browserReload(rig.target)) == .accepted)
            #expect(await rig.person(navigate(rig, path: "~/site/a.html")) == .accepted)
            #expect(rig.fake.requests(op: BrowserHostOp.nav).first?.args["url"] == URL(filePath: file.path(percentEncoded: false)).absoluteString)
        }
    }

    /// A missing file, a folder, a path with an address, or no file service: refused before the host.
    @Test func refusalsNeverReachTheHost() async throws {
        try await withRig { rig in
            let folder = rig.f.temp.url.appending(path: "site", directoryHint: .isDirectory)
            let file = try page("a.html", in: folder)
            expectFailure(.notFound, await rig.person(navigate(rig, path: folder.appending(path: "gone.html").path(percentEncoded: false))))
            expectFailure(.notFound, await rig.person(navigate(rig, path: "~/nowhere/x.html")))
            expectFailure(.invalidRequest, await rig.person(navigate(rig, path: folder.path(percentEncoded: false))))
            expectFailure(.invalidRequest, await rig.person(navigate(rig, path: file.path(percentEncoded: false), url: "https://b.test/")))
            expectFailure(.invalidRequest, await rig.person(navigate(rig, path: "")))
            let unknown = BrowserTabID(host: ManagerFixture.host, local: "nope")
            expectFailure(.notFound, await rig.person(.browserNavigate(BrowserNavigateParams(tabID: unknown, url: "", path: file.path(percentEncoded: false)))))
            #expect(rig.fake.launchCount == 0, "nothing reached the host")
        }
        try await withRig(files: false) { rig in
            expectFailure(.invalidRequest, await rig.person(navigate(rig, path: "/tmp")))
            #expect(rig.fake.launchCount == 0)
        }
    }

    /// The path rides the same rules as a url: a tool navigates its own session's tab as the agent, never another's.
    @Test func aToolNavigatesOnlyItsOwnTabByPath() async throws {
        try await withRig { rig in
            let file = try page("a.html", in: rig.f.temp.url.appending(path: "site", directoryHint: .isDirectory))
            let path = file.path(percentEncoded: false)
            #expect(await rig.scoped(navigate(rig, path: path)) == .accepted)
            let create = rig.fake.requests(op: BrowserHostOp.tabCreate).first
            #expect(create?.args["url"] == URL(filePath: path).absoluteString)
            #expect(create?.args["origin"] == "agent")
            let other = try await rig.f.rootSession(named: "other")
            guard case .browserTab(let theirs) = await rig.person(.browserOpen(BrowserOpenParams(sessionID: other.id, url: "https://c.test/"))) else {
                Issue.record("no tab in the other session"); return
            }
            guard case .failure = await rig.scoped(.browserNavigate(BrowserNavigateParams(tabID: theirs, url: "", path: path))) else {
                Issue.record("a tool navigated another session's tab"); return
            }
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).count == 1)
        }
    }
}
