import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateHostTests {
    static let session = Fixtures.session("main", in: Fixtures.project())
    static let h1 = HostRef.remote("h-0a1b2c3d")
    static let h2 = HostRef.remote("h-ffffffff")

    static func state(host: HostRef?) -> ClientSceneState {
        ClientSceneState(selectedHost: host, selectedSession: session.id)
    }

    @Test func reconcileDropsARemovedHostAndItsSelectedSession() {
        let result = Self.state(host: Self.h1).reconciled(withHosts: [.local, Self.h2])
        #expect(result.selectedHost == nil)
        #expect(result.selectedSession == nil)
    }

    @Test func reconcileKeepsAKnownHostAndSession() {
        let result = Self.state(host: Self.h1).reconciled(withHosts: [.local, Self.h1])
        #expect(result.selectedHost == Self.h1)
        #expect(result.selectedSession == Self.session.id)
    }

    @Test func thisMacIsAlwaysValidEvenWithNoHosts() {
        let result = Self.state(host: nil).reconciled(withHosts: [])
        #expect(result.selectedHost == nil)
        #expect(result.selectedSession == Self.session.id)
        #expect(Self.state(host: .local).reconciled(withHosts: []).selectedSession == Self.session.id)
    }

    @Test func selectingADifferentHostClearsTheSession() {
        var state = Self.state(host: nil)
        state.selectHost(Self.h1)
        #expect(state.selectedHost == Self.h1)
        #expect(state.selectedSession == nil)
        state.selectedSession = Self.session.id
        state.selectHost(.local)
        #expect(state.selectedHost == nil)
        #expect(state.selectedSession == nil)
    }

    @Test func selectingTheSameHostKeepsTheSession() {
        var remote = Self.state(host: Self.h1)
        remote.selectHost(Self.h1)
        #expect(remote.selectedSession == Self.session.id)
        var local = Self.state(host: nil)
        local.selectHost(.local)
        #expect(local.selectedHost == nil)
        #expect(local.selectedSession == Self.session.id)
    }

    @Test func aSelectedRemoteHostRoundTrips() throws {
        var state = ClientSceneState()
        state.selectHost(Self.h1)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(decoded.selectedHost == Self.h1)
    }

    @Test func aStoredUnknownHostDecodesAndReconcilesToThisMac() throws {
        let json = #"{"selectedHost":"remote:h-deadbeef","selectedSession":"\#(Self.session.id.description)","sidebarFilter":"x"}"#
        let state = try #require(ClientSceneState(encoded: json))
        #expect(state.selectedHost == .remote("h-deadbeef"))
        let result = state.reconciled(withHosts: [.local])
        #expect(result.selectedHost == nil)
        #expect(result.selectedSession == nil)
        #expect(!result.encoded().contains("sidebarFilter"))
    }

    @Test func hostileHostIdsAreNotKnownHosts() throws {
        for raw in ["remote:", "remote", "../etc", "cloud:x", "remote:h-1/../x"] {
            let state = try #require(ClientSceneState(encoded: #"{"selectedHost":"\#(raw)","sidebarFilter":"k"}"#))
            #expect(state.reconciled(withHosts: [.local, Self.h1]).selectedHost == nil)
            #expect(state.selectedSession == nil)
        }
    }

    @Test func aStateWithoutSelectedHostDecodesAsThisMac() throws {
        let state = try #require(ClientSceneState(encoded: #"{"sidebarFilter":"old"}"#))
        #expect(state.selectedHost == nil)
        #expect(state.reconciled(withHosts: [.local]) == state)
    }
}

/// A client without This Mac (iOS, #434): the shown host is always an explicit registered one.
@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateRemoteOnlyTests {
    typealias T = ClientSceneStateHostTests

    @Test func noSelectionShowsTheFirstHostAndKeepsNoSession() {
        var state = T.state(host: nil)
        state.showFirstHostIfNeeded(among: [T.h1, T.h2])
        #expect(state.selectedHost == T.h1)
        #expect(state.selectedSession == nil)
    }

    @Test func aRegisteredSelectionIsKeptWithItsSession() {
        var state = T.state(host: T.h2)
        state.showFirstHostIfNeeded(among: [T.h1, T.h2])
        #expect(state.selectedHost == T.h2)
        #expect(state.selectedSession == T.session.id)
    }

    @Test func aRemovedSelectionMovesToTheFirstHostLeft() {
        var state = T.state(host: T.h1)
        state.showFirstHostIfNeeded(among: [T.h2])
        #expect(state.selectedHost == T.h2)
        #expect(state.selectedSession == nil)
    }

    @Test func noHostsLeavesTheStateAlone() {
        var state = T.state(host: T.h1)
        state.showFirstHostIfNeeded(among: [])
        #expect(state == T.state(host: T.h1))
    }

    /// Collapse keys are per shown host: after the fallback they key the shown host, never `local`.
    @Test func collapseKeysFollowTheShownHost() {
        var state = T.state(host: nil)
        state.showFirstHostIfNeeded(among: [T.h1])
        let group = GroupID(host: Fixtures.host, local: "g")
        state.setGroup(group, collapsed: true)
        #expect(state.collapsedGroups == ["\(T.h1.rawValue)\n\(group.description)"])
    }
}
