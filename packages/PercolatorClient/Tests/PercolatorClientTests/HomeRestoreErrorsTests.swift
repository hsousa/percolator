import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@Suite(.timeLimit(.minutes(1))) struct HomeRestoreErrorsTests {
    static let a = SessionID(host: HostID(rawValue: "h"), local: "a")
    static let b = SessionID(host: HostID(rawValue: "h"), local: "b")

    @Test func eachFailureIsKeptForItsOwnSession() {
        var errors = HomeRestoreErrors()
        errors.finish(Self.a, failure: "Worktree gone")
        errors.finish(Self.b, failure: "Not found")
        #expect(errors[Self.a] == "Worktree gone")
        #expect(errors[Self.b] == "Not found")
    }

    @Test func startingARestoreClearsOnlyThatSessionsError() {
        var errors = HomeRestoreErrors()
        errors.finish(Self.a, failure: "x")
        errors.finish(Self.b, failure: "y")
        errors.start([Self.a])
        #expect(errors[Self.a] == nil)
        #expect(errors[Self.b] == "y")
    }

    @Test func aSuccessfulRestoreClearsItsError() {
        var errors = HomeRestoreErrors()
        errors.finish(Self.a, failure: "x")
        errors.finish(Self.a, failure: nil)
        #expect(errors[Self.a] == nil)
        #expect(errors.isEmpty)
    }

    @Test func sessionsThatLeftTheHistoryLoseTheirErrors() {
        var errors = HomeRestoreErrors()
        errors.finish(Self.a, failure: "x")
        errors.finish(Self.b, failure: "y")
        errors.keep(only: [Self.b])
        #expect(errors[Self.a] == nil)
        #expect(errors[Self.b] == "y")
    }
}

/// #892: restores in flight, shared by the Mac and iOS history views.
@Suite(.timeLimit(.minutes(1))) struct HomeRestoreProgressTests {
    static let a = SessionID(host: HostID(rawValue: "h"), local: "a")
    static let b = SessionID(host: HostID(rawValue: "h"), local: "b")

    @Test func startTakesOnlySessionsNotAlreadyRestoring() {
        var errors = HomeRestoreErrors()
        #expect(errors.start([Self.a]) == [Self.a])
        #expect(errors.isRestoring(Self.a))
        errors.finish(Self.b, failure: "y")
        #expect(errors.start([Self.a, Self.b]) == [Self.b])
        #expect(errors.isRestoring(Self.b))
        #expect(errors[Self.b] == nil)
    }

    @Test func aRestoreInFlightKeepsItsErrorUntilItEnds() {
        var errors = HomeRestoreErrors()
        _ = errors.start([Self.a])
        errors.finish(Self.a, failure: "x")
        #expect(!errors.isRestoring(Self.a))
        #expect(errors[Self.a] == "x")
        // Starting it again while a second start is in flight changes nothing.
        _ = errors.start([Self.a])
        #expect(errors.start([Self.a]).isEmpty)
        #expect(errors.isRestoring(Self.a))
    }

    @Test func noneRestoringIsDisjoint() {
        var errors = HomeRestoreErrors()
        _ = errors.start([Self.a])
        #expect(!errors.isRestoring(any: [Self.b]))
        #expect(errors.isRestoring(any: [Self.a, Self.b]))
    }
}
