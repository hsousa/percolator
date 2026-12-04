import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

/// The iOS local split (#1263): per session, client only, tolerant on read.
@Suite(.timeLimit(.minutes(1))) struct ClientSceneStateSplitTests {
    static let project = Fixtures.project()
    static let session = Fixtures.session("main", in: project)
    static let other = Fixtures.session("other", in: project)

    @Test func aSessionWithoutASplitHasNone() {
        #expect(ClientSceneState().split(for: Self.session.id) == nil)
    }

    @Test func aSplitRoundTripsPerSession() throws {
        var state = ClientSceneState()
        let split = SessionSplit(isShown: true, left: .files, right: .diff, rightFraction: 0.35, userClosed: false)
        state.setSplit(split, for: Self.session.id)
        state.setSplit(SessionSplit(isShown: false, userClosed: true), for: Self.other.id)
        let decoded = try #require(ClientSceneState(encoded: state.encoded()))
        #expect(decoded == state)
        #expect(decoded.split(for: Self.session.id) == split)
        #expect(decoded.split(for: Self.other.id)?.userClosed == true)
        #expect(decoded.split(for: Self.other.id)?.left == nil)
    }

    @Test func anOlderStringWithoutSplitsDecodesWithNone() throws {
        let decoded = try #require(ClientSceneState(encoded: #"{"selections":{}}"#))
        #expect(decoded.splits.isEmpty)
    }

    /// A newer app's split (unknown fields, a field of another type) keeps what reads; an unreadable entry drops alone.
    @Test func aHostileSplitKeepsWhatReads() throws {
        let key = Self.session.id.description
        let otherKey = Self.other.id.description
        let json = """
        {"splits":{"\(key)":{"isShown":"yes","left":{"kind":"diff"},"rightFraction":"wide","userClosed":7,"pane":3},
        "\(otherKey)":[1,2]}}
        """
        let decoded = try #require(ClientSceneState(encoded: json))
        let split = try #require(decoded.split(for: Self.session.id))
        #expect(split.isShown == nil)
        #expect(split.rightFraction == nil)
        #expect(!split.userClosed)
        #expect(decoded.split(for: Self.other.id) == nil)
    }

    @Test func anEmptySplitIsNotStored() {
        var state = ClientSceneState()
        state.setSplit(SessionSplit(isShown: true), for: Self.session.id)
        state.setSplit(SessionSplit(), for: Self.session.id)
        #expect(state.splits.isEmpty)
    }

    @Test func reconcilingDropsTheSplitsOfGoneSessions() {
        var state = ClientSceneState()
        state.setSplit(SessionSplit(isShown: true), for: Self.session.id)
        state.setSplit(SessionSplit(isShown: true), for: Self.other.id)
        let kept = state.reconciled(with: [Self.session])
        #expect(kept.split(for: Self.session.id) != nil)
        #expect(kept.split(for: Self.other.id) == nil)
    }
}
