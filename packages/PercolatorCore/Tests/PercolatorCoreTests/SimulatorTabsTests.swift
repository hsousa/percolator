import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimulatorTabsTests {
    static let host = HostID(rawValue: "h")
    static let agent = AgentID(host: host, local: "a")
    static let first = SimulatorTabID(host: host, local: "s1")
    static let fresh = SimulatorTabID(host: host, local: "s2")
    static let phone = "6F1D2B3A-0000-4000-8000-000000000001"
    static let pad = "6F1D2B3A-0000-4000-8000-000000000002"

    static func session(tabs: [SimulatorTab]? = nil, layout: SessionLayout? = nil) -> Session {
        Session(id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
                status: .idle, agents: [Agent(id: agent, conversationID: nil, previousConversationIDs: [])],
                createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0), layout: layout, simulatorTabs: tabs)
    }

    private func code(_ body: () throws -> Void) -> ProtocolError.Code? {
        do { try body(); return nil } catch let error as ProtocolError { return error.code } catch { return .internalError }
    }

    @Test func openingWithoutADeviceAddsATabAtTheEndOfTheSideRegionAndShowsIt() throws {
        let (session, id) = try SimulatorTabs.open(udid: nil, region: .side, in: Self.session(), newID: Self.fresh)
        #expect(id == Self.fresh)
        #expect(session.simulatorTabs == [SimulatorTab(id: Self.fresh)])
        #expect(session.layout?.side == [.simulator(Self.fresh)])
        #expect(session.layout?.sideCollapsed == false)
    }

    @Test func openingADeviceAlreadyInATabReusesItAndPlacesItIfUnplaced() throws {
        let tabs = [SimulatorTab(id: Self.first, udid: Self.phone)]
        let (session, id) = try SimulatorTabs.open(udid: Self.phone, region: .main, in: Self.session(tabs: tabs), newID: Self.fresh)
        #expect(id == Self.first)
        #expect(session.simulatorTabs == tabs)
        #expect(session.layout?.main.last == .simulator(Self.first))
    }

    /// #666: a new simulator tab joins the region where the session's simulator tabs are.
    @Test func aNewTabJoinsItsSiblingsAndDefaultsToSide() throws {
        let layout = SessionLayout(main: [.agent(Self.agent)], bottom: [.simulator(Self.first)])
        let before = Self.session(tabs: [SimulatorTab(id: Self.first, udid: Self.phone)], layout: layout)
        let (joined, _) = try SimulatorTabs.open(udid: Self.pad, region: nil, in: before, newID: Self.fresh)
        #expect(joined.layout?.bottom == [.simulator(Self.first), .simulator(Self.fresh)])
        let (alone, _) = try SimulatorTabs.open(udid: nil, region: nil, in: Self.session(), newID: Self.fresh)
        #expect(alone.layout?.side == [.simulator(Self.fresh)])
    }

    @Test func tabsWithoutADeviceAreSeparateTabsAndTheCapHolds() throws {
        var session = Self.session()
        for n in 0..<SimulatorTabs.maxTabs {
            session = try SimulatorTabs.open(udid: nil, region: .side, in: session, newID: SimulatorTabID(host: Self.host, local: "t\(n)")).session
        }
        #expect(session.simulatorTabs?.count == SimulatorTabs.maxTabs)
        #expect(code { _ = try SimulatorTabs.open(udid: nil, region: .side, in: session, newID: Self.fresh) } == .invalidRequest)
    }

    @Test func udidSpellingsOfOneDeviceShareATabAndAreStoredCanonically() throws {
        let (opened, id) = try SimulatorTabs.open(udid: Self.phone.lowercased(), region: .side, in: Self.session(), newID: Self.fresh)
        #expect(opened.simulatorTabs == [SimulatorTab(id: Self.fresh, udid: Self.phone)])
        let (again, same) = try SimulatorTabs.open(udid: Self.phone, region: .side, in: opened, newID: Self.first)
        #expect(same == id)
        #expect(again.simulatorTabs?.count == 1)
        let params = SimulatorTabDeviceParams(sessionID: opened.id, tabID: id, udid: Self.pad.lowercased())
        #expect(try SimulatorTabs.setDevice(params, in: opened).simulatorTabs == [SimulatorTab(id: id, udid: Self.pad)])
    }

    @Test func aMalformedUDIDIsRefusedEverywhere() {
        #expect(code { _ = try SimulatorTabs.open(udid: "--help", region: .side, in: Self.session(), newID: Self.fresh) } == .invalidRequest)
        let params = SimulatorTabDeviceParams(sessionID: Self.session().id, tabID: Self.first, udid: "../x")
        #expect(code { _ = try SimulatorTabs.setDevice(params, in: Self.session(tabs: [SimulatorTab(id: Self.first)])) } == .invalidRequest)
    }

    @Test func settingTheDeviceStoresItAndAnUnknownTabIsNotFound() throws {
        let session = Self.session(tabs: [SimulatorTab(id: Self.first)])
        let params = SimulatorTabDeviceParams(sessionID: session.id, tabID: Self.first, udid: Self.pad)
        #expect(try SimulatorTabs.setDevice(params, in: session).simulatorTabs == [SimulatorTab(id: Self.first, udid: Self.pad)])
        let unknown = SimulatorTabDeviceParams(sessionID: session.id, tabID: Self.fresh, udid: Self.pad)
        #expect(code { _ = try SimulatorTabs.setDevice(unknown, in: session) } == .notFound)
    }

    @Test func closingTheTabsSurfaceRemovesItUnlessTheBatchReopensIt() {
        let tabs = [SimulatorTab(id: Self.first, udid: Self.phone), SimulatorTab(id: Self.fresh)]
        let session = Self.session(tabs: tabs)
        let closedOnly = SessionLayout(main: [.agent(Self.agent)], side: [.simulator(Self.fresh)])
        #expect(SimulatorTabs.removingClosed(by: [.closeTab(.simulator(Self.first))], from: session, layout: closedOnly) == [SimulatorTab(id: Self.fresh)])
        let reopened = SessionLayout(main: [.agent(Self.agent), .simulator(Self.first)], side: [.simulator(Self.fresh)])
        #expect(SimulatorTabs.removingClosed(by: [.closeTab(.simulator(Self.first)), .openTab(.simulator(Self.first), in: .main, at: nil)],
                                             from: session, layout: reopened) == tabs)
        let none = SessionLayout(main: [.agent(Self.agent)])
        #expect(SimulatorTabs.removingClosed(by: [.closeTab(.simulator(Self.first)), .closeTab(.simulator(Self.fresh))], from: session, layout: none) == nil)
    }

    @Test func onlyUnarchivedSessionsShowADevice() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let store = StateStore(paths: paths, hub: EventHub())
        try await store.load()
        let tabs = [SimulatorTab(id: Self.first, udid: Self.phone), SimulatorTab(id: Self.fresh)]
        var archived = Self.session(tabs: [SimulatorTab(id: Self.fresh, udid: Self.pad)])
        archived.id = SessionID(host: Self.host, local: "gone")
        archived.status = .archived
        let project = Project(id: Self.session().projectID, name: "snout", path: "/x/snout", isGitRepository: true)
        try await store.addProject(at: project.path) { project }
        try await store.insert(Self.session(tabs: tabs))
        try await store.insert(archived)
        #expect(await store.shownSimulatorUDIDs == [Self.phone])
    }

    @Test func theLayoutOpensOnlyATabTheSessionHoldsAndRefusesHostileKinds() {
        let session = Self.session(tabs: [SimulatorTab(id: Self.first)])
        let layout = session.effectiveLayout
        #expect(code { _ = try LayoutEngine.apply(.openTab(.simulator(Self.fresh), in: .main, at: nil), to: layout, in: session) } == .notFound)
        #expect(code { _ = try LayoutEngine.apply(.openTab(.simulator(Self.first), in: .main, at: nil), to: layout, in: session) } == nil)
        #expect(code { _ = try LayoutEngine.apply(.openTab(.unknown(kind: "simulator3", id: "h:x"), in: .main, at: nil), to: layout, in: session) } == .invalidRequest)
    }
}
