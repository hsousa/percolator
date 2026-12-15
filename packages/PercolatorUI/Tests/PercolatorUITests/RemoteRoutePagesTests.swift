import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1411: the picker and host-choice palette steps of a remote link.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RemoteRoutePagesTests {
    static let key = RemoteKey(parsing: "acme/demo")!

    static func match(_ host: HostRef, _ local: String, _ name: String, path: String) -> RemoteMatch {
        RemoteMatch(host: host, project: Project(
            id: ProjectID(host: HostID(rawValue: "h"), local: local), name: name, path: path, isGitRepository: true))
    }

    func items(_ page: PalettePage) -> [PaletteItem] {
        guard case .list(let items) = page.content else { return [] }
        return items
    }

    @Test func thePickerListsEveryMatchWithItsPathAndHostAndOpensThePick() throws {
        let local = Self.match(.local, "a", "demo", path: "/Users/me/src/demo")
        let studio = Self.match(.remote("studio"), "b", "fork", path: "/srv/fork")
        let opened = Recorded<RemoteMatch>()
        let page = RemoteRoutePages.picker(Self.key, matches: [local, studio], hostName: { $0 == .local ? "This Mac" : "Studio" }) {
            opened.values.append($0)
        }
        #expect(page.title == "Open acme/demo in…")
        let rows = items(page)
        #expect(rows.map(\.title) == ["demo", "fork"])
        #expect(rows.map(\.subtitle) == ["~/src/demo · This Mac", "/srv/fork · Studio"])
        #expect(rows.map(\.host) == [.local, .remote("studio")])
        #expect(Set(rows.map(\.id)).count == 2)
        #expect(rows.allSatisfy { !$0.recordsUse })
        guard case .run(let open) = try #require(rows.last?.actions.first).effect else { Issue.record("not a run"); return }
        open()
        #expect(opened.values == [studio])
    }

    @Test func theHostChoicePushesAddProjectOnThePickedHost() throws {
        let asked = Recorded<HostRef>()
        let page = RemoteRoutePages.hostChoice(Self.key, hosts: [.local, .remote("studio")], hostName: { $0.rawValue }) { host in
            asked.values.append(host)
            return nil
        }
        #expect(page.title == "Add acme/demo on…")
        let rows = items(page)
        #expect(rows.map(\.id) == [RemoteRoutePages.hostID(.local), RemoteRoutePages.hostID(.remote("studio"))])
        guard case .pushPage(let make) = try #require(rows.last?.actions.first).effect else { Issue.record("not a push"); return }
        #expect(make() == nil)
        #expect(asked.values == [.remote("studio")])
    }
}

@MainActor private final class Recorded<Value> {
    var values: [Value] = []
}
