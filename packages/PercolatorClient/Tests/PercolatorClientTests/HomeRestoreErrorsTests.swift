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
