import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// Navigation history (#367): the sessions and project pages one window visited, Back/Forward through them, and where an
/// archive lands. Client-only, per window.
@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateHistoryTests {
    static let project = Fixtures.project()
    static let other = Fixtures.project("other")
    static let a = Fixtures.session("a", in: project).id
    static let b = Fixtures.session("b", in: project).id
    static let c = Fixtures.session("c", in: project).id
    static let remote = HostRef.remote("h-0a1b2c3d")
    static let all: @Sendable (SceneSelection) -> Bool = { _ in true }

    private static func visited(_ selections: SceneSelection...) -> ClientSceneState {
        var state = ClientSceneState()
        for selection in selections { state.selection = selection }
        return state
    }

    @Test func backAndForwardWalkTheVisitedSelections() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .session(Self.c))
        #expect(state.canGoBack && !state.canGoForward)
        let moved1 = state.goBack(isLive: Self.all)
        #expect(moved1)
        #expect(state.selection == .session(Self.b))
        let moved2 = state.goBack(isLive: Self.all)
        #expect(moved2)
        #expect(state.selection == .session(Self.a))
        let again = state.goBack(isLive: Self.all)
        #expect(!state.canGoBack && !again)
        let moved3 = state.goForward(isLive: Self.all)
        #expect(moved3)
        let moved4 = state.goForward(isLive: Self.all)
        #expect(moved4)
        #expect(state.selection == .session(Self.c))
        let beyond = state.goForward(isLive: Self.all)
        #expect(!state.canGoForward && !beyond)
    }

    @Test func goingBackAndForwardRecordsNoVisit() {
        var state = Self.visited(.session(Self.a), .session(Self.b))
        state.goBack(isLive: Self.all)
        state.goForward(isLive: Self.all)
        #expect(state.history.entries == [.session(Self.a), .session(Self.b)])
        #expect(state.history.cursor == 1)
    }

    @Test func aNewVisitAfterBackDropsTheForwardEntries() {
        var state = Self.visited(.session(Self.a), .session(Self.b))
        state.goBack(isLive: Self.all)
        state.selection = .session(Self.c)
        #expect(state.history.entries == [.session(Self.a), .session(Self.c)])
        #expect(!state.canGoForward)
    }

    @Test func reselectingTheCurrentSelectionAddsNothing() {
        var state = Self.visited(.session(Self.a), .session(Self.a))
        state.selection = .session(Self.a)
        #expect(state.history.entries == [.session(Self.a)])
        #expect(!state.canGoBack)
    }

    @Test func clearingTheSelectionKeepsTheHistory() {
        var state = Self.visited(.session(Self.a), .session(Self.b))
        state.selection = nil
        #expect(state.history.entries.count == 2)
        // Back from nowhere shows the entry the cursor is on, not the one before it.
        #expect(state.canGoBack)
        let moved5 = state.goBack(isLive: Self.all)
        #expect(moved5)
        #expect(state.selection == .session(Self.b))
    }

    @Test func projectPagesAreVisits() {
        var state = Self.visited(.session(Self.a), .project(Self.project.id), .session(Self.b))
        state.goBack(isLive: Self.all)
        #expect(state.selection == .project(Self.project.id))
        #expect(state.selectedSession == nil)
        state.goBack(isLive: Self.all)
        #expect(state.selection == .session(Self.a))
    }

    @Test func theHistoryIsBounded() {
        var state = ClientSceneState()
        for index in 0 ..< SelectionHistory.maxEntries + 20 {
            state.selection = .session(SessionID(host: Fixtures.host, local: "s-\(index)"))
        }
        #expect(state.history.entries.count == SelectionHistory.maxEntries)
        #expect(state.history.cursor == SelectionHistory.maxEntries - 1)
        #expect(state.selection == state.history.entries.last)
    }

    @Test func backSkipsEntriesThatAreNotLive() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .session(Self.c))
        let moved6 = state.goBack(isLive: { $0 != .session(Self.b) })
        #expect(moved6)
        #expect(state.selection == .session(Self.a))
        // Nothing live that way: unchanged.
        var stuck = Self.visited(.session(Self.a), .session(Self.b))
        let moved7 = stuck.goBack(isLive: { $0 == .session(Self.b) })
        #expect(!moved7)
        #expect(stuck.selection == .session(Self.b))
        #expect(stuck.history.cursor == 1)
    }

    // MARK: Pruning

    @Test func reconcilingDropsGoneSessionsAndKeepsTheCursorOnTheSameEntry() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .session(Self.c))
        let kept = [Fixtures.session("a", in: Self.project), Fixtures.session("c", in: Self.project)]
        state = state.reconciled(with: kept)
        #expect(state.history.entries == [.session(Self.a), .session(Self.c)])
        #expect(state.history.cursor == 1)
        #expect(state.selection == .session(Self.c))
    }

    @Test func reconcilingDropsAGoneProjectPage() {
        var state = Self.visited(.project(Self.other.id), .session(Self.a))
        state = state.reconciled(withProjects: [Self.project])
        #expect(state.history.entries == [.session(Self.a)])
        #expect(state.history.cursor == 0)
    }

    @Test func switchingHostClearsTheHistory() {
        var state = Self.visited(.session(Self.a), .session(Self.b))
        state.selectHost(Self.remote)
        #expect(state.history.entries.isEmpty)
        #expect(!state.canGoBack && !state.canGoForward)
    }

    @Test func aRemovedHostClearsTheHistory() {
        var state = ClientSceneState(selectedHost: Self.remote)
        state.selection = .session(Self.a)
        state.selection = .session(Self.b)
        state = state.reconciled(withHosts: [])
        #expect(state.history.entries.isEmpty)
    }

    // MARK: Persistence

    @Test func theHistoryRoundTrips() throws {
        var state = Self.visited(.session(Self.a), .project(Self.project.id), .session(Self.b))
        state.goBack(isLive: Self.all)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(decoded.history.cursor == 1)
    }

    @Test func anOlderStateStartsItsHistoryAtTheRestoredSelection() throws {
        let decoded = try #require(ClientSceneState(encoded: #"{"selectedSession":"h:s-a"}"#))
        #expect(decoded.history.entries == [.session(Self.a)])
        #expect(!decoded.canGoBack)
    }

    @Test func aHostileHistoryIsClampedAndUnreadableEntriesDrop() throws {
        let text = #"{"history":{"entries":[{"session":{"_0":"h:s-a"}},"junk",{"project":{"_0":"h:p-x"}}],"cursor":99}}"#
        let decoded = try #require(ClientSceneState(encoded: text))
        #expect(decoded.history.entries.count <= 2)
        #expect(decoded.history.entries.indices.contains(decoded.history.cursor) || decoded.history.entries.isEmpty)
        let negative = try #require(ClientSceneState(encoded: #"{"history":{"entries":[],"cursor":-4}}"#))
        #expect(negative.history.cursor == 0)
        let wrongType = try #require(ClientSceneState(encoded: #"{"history":"nope","selectedSession":"h:s-a"}"#))
        #expect(wrongType.selection == .session(Self.a))
        #expect(wrongType.history.entries == [.session(Self.a)])
    }

    // MARK: Archive landing

    @Test func archivingTheShownSessionLandsOnThePreviousSessionInHistory() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .project(Self.project.id), .session(Self.c))
        let moved8 = state.landAfterArchiving(Self.c, project: Self.project.id, isLive: Self.all)
        #expect(moved8)
        // The project page between them is not a session.
        #expect(state.selection == .session(Self.b))
        #expect(!state.history.entries.contains(.session(Self.c)))
        #expect(state.history.entries[state.history.cursor] == .session(Self.b))
    }

    @Test func archivingSkipsHistorySessionsThatAreNotLive() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .session(Self.c))
        let moved9 = state.landAfterArchiving(Self.c, project: Self.project.id, isLive: { $0 != .session(Self.b) })
        #expect(moved9)
        #expect(state.selection == .session(Self.a))
    }

    @Test func archivingWithNoPreviousSessionLandsOnItsProjectPage() {
        var state = Self.visited(.session(Self.a))
        let moved10 = state.landAfterArchiving(Self.a, project: Self.project.id, isLive: Self.all)
        #expect(moved10)
        #expect(state.selection == .project(Self.project.id))
        #expect(!state.history.entries.contains(.session(Self.a)))
    }

    @Test func archivingAnotherSessionChangesNothingButItsHistoryEntries() {
        var state = Self.visited(.session(Self.a), .session(Self.b), .session(Self.c))
        let moved11 = state.landAfterArchiving(Self.a, project: Self.project.id, isLive: Self.all)
        #expect(!moved11)
        #expect(state.selection == .session(Self.c))
        #expect(state.history.entries == [.session(Self.b), .session(Self.c)])
        #expect(state.history.cursor == 1)
    }

    @Test func archivingWhileOnAProjectPageDoesNotMoveIt() {
        var state = Self.visited(.session(Self.a), .project(Self.project.id))
        let moved12 = state.landAfterArchiving(Self.a, project: Self.project.id, isLive: Self.all)
        #expect(!moved12)
        #expect(state.selection == .project(Self.project.id))
    }

    // MARK: Previous / next session

    @Test func cyclingSessionsWrapsAroundTheSidebarOrder() {
        let order = [Self.a, Self.b, Self.c]
        #expect(ClientSceneState.cycledSession(from: Self.a, in: order, step: 1) == Self.b)
        #expect(ClientSceneState.cycledSession(from: Self.c, in: order, step: 1) == Self.a)
        #expect(ClientSceneState.cycledSession(from: Self.a, in: order, step: -1) == Self.c)
        #expect(ClientSceneState.cycledSession(from: Self.b, in: order, step: -1) == Self.a)
    }

    @Test func cyclingFromNoSessionStartsAtAnEnd() {
        let order = [Self.a, Self.b, Self.c]
        #expect(ClientSceneState.cycledSession(from: nil, in: order, step: 1) == Self.a)
        #expect(ClientSceneState.cycledSession(from: nil, in: order, step: -1) == Self.c)
        // Not in the list (collapsed away): same as none.
        let absent = Fixtures.session("zz", in: Self.project).id
        #expect(ClientSceneState.cycledSession(from: absent, in: order, step: 1) == Self.a)
    }

    @Test func cyclingAnEmptyOrAloneListGoesNowhere() {
        #expect(ClientSceneState.cycledSession(from: nil, in: [], step: 1) == nil)
        #expect(ClientSceneState.cycledSession(from: Self.a, in: [Self.a], step: 1) == nil)
    }
}
