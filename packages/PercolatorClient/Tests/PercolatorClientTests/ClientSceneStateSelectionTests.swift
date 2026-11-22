import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Session-or-project selection (#892): one of the two, restored with the window, dropped when its target is gone.
@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateSelectionTests {
    static let project = Fixtures.project()
    static let other = Fixtures.project("other")
    static let session = Fixtures.session("main", in: project)
    static let remote = HostRef.remote("h-0a1b2c3d")

    @Test func selectingAProjectClearsTheSessionAndBack() {
        var state = ClientSceneState(selectedSession: Self.session.id)
        state.selection = .project(Self.project.id)
        #expect(state.selectedProject == Self.project.id)
        #expect(state.selectedSession == nil)
        state.selection = .session(Self.session.id)
        #expect(state.selectedSession == Self.session.id)
        #expect(state.selectedProject == nil)
        state.selection = nil
        #expect(state.selectedSession == nil && state.selectedProject == nil)
    }

    @Test func settingEitherFieldDirectlyKeepsOnlyOne() {
        var state = ClientSceneState()
        state.selectedProject = Self.project.id
        state.selectedSession = Self.session.id
        #expect(state.selection == .session(Self.session.id))
        state.selectedProject = Self.other.id
        #expect(state.selection == .project(Self.other.id))
        // Clearing one that isn't selected leaves the other.
        state.selectedSession = nil
        #expect(state.selection == .project(Self.other.id))
    }

    @Test func aSelectedProjectRoundTrips() throws {
        var state = ClientSceneState()
        state.selection = .project(Self.project.id)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded.selection == .project(Self.project.id))
        #expect(decoded == state)
    }

    @Test func anOlderStateRestoresItsSession() throws {
        let older = #"{"selectedSession":"h:s-main"}"#
        let decoded = try #require(ClientSceneState(encoded: older))
        #expect(decoded.selection == .session(Self.session.id))
    }

    @Test func aHostileStateWithBothKeepsTheSession() throws {
        let both = #"{"selectedSession":"h:s-main","selectedProject":"h:p-demo"}"#
        let decoded = try #require(ClientSceneState(encoded: both))
        #expect(decoded.selection == .session(Self.session.id))
    }

    @Test func anUnreadableProjectDropsOnlyItself() throws {
        let odd = #"{"selectedProject":42,"simulatorShowsFrame":false}"#
        let decoded = try #require(ClientSceneState(encoded: odd))
        #expect(decoded.selection == nil)
        #expect(decoded.simulatorShowsFrame == false)
    }

    @Test func aGoneProjectFallsBackToNothing() {
        let state = ClientSceneState(selectedProject: Self.other.id)
        #expect(state.reconciled(withProjects: [Self.project]).selection == nil)
        #expect(state.reconciled(withProjects: [Self.project, Self.other]).selection == .project(Self.other.id))
    }

    @Test func reconcilingProjectsLeavesASessionSelection() {
        let state = ClientSceneState(selectedSession: Self.session.id)
        #expect(state.reconciled(withProjects: []).selection == .session(Self.session.id))
    }

    @Test func reconcilingSessionsLeavesAProjectSelection() {
        let state = ClientSceneState(selectedProject: Self.project.id)
        #expect(state.reconciled(with: []).selection == .project(Self.project.id))
    }

    @Test func aHostSwitchClearsAProjectSelection() {
        var state = ClientSceneState(selectedProject: Self.project.id)
        state.selectHost(Self.remote)
        #expect(state.selection == nil)
        var same = ClientSceneState(selectedHost: Self.remote, selectedProject: Self.project.id)
        same.selectHost(Self.remote)
        #expect(same.selection == .project(Self.project.id))
    }

    @Test func aRemovedHostClearsAProjectSelection() {
        let state = ClientSceneState(selectedHost: Self.remote, selectedProject: Self.project.id)
        #expect(state.reconciled(withHosts: [.local]).selection == nil)
    }

    @Test func showingTheFirstHostClearsAProjectSelection() {
        var state = ClientSceneState(selectedProject: Self.project.id)
        state.showFirstHostIfNeeded(among: [Self.remote])
        #expect(state.selection == nil)
    }

    @Test func aRevealIgnoresAProjectSelection() {
        var state = ClientSceneState(selectedProject: Self.project.id)
        let reveal = LayoutRevealParams(sessionID: Self.session.id, surface: .diff)
        let applied = state.reveal(reveal, on: .local, session: Self.session)
        #expect(!applied)
        #expect(state.selection == .project(Self.project.id))
    }
}
