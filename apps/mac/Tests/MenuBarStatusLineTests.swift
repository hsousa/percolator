import PercolatorClient
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) @MainActor struct MenuBarStatusLineTests {
    @Test func connectedShowsTheDaemonsVersionAndProtocol() {
        let line = MenuBarStatusLine.make(
            connection: .connected(daemonVersion: "26.1"), welcome: ("26.1", 60), mismatch: nil, mismatchText: nil)
        #expect(line == .connected(version: "26.1", protocolVersion: 60))
        #expect(line.text == "Daemon v26.1 · protocol 60")
        #expect(line.note == nil)
    }

    @Test func aVersionThatAlreadyStartsWithVIsNotDoubled() {
        let line = MenuBarStatusLine.make(
            connection: .connected(daemonVersion: "v26.1"), welcome: ("v26.1", 60), mismatch: nil, mismatchText: nil)
        #expect(line.text == "Daemon v26.1 · protocol 60")
    }

    @Test func connectedWithoutAWelcomeReadsAsReconnecting() {
        let line = MenuBarStatusLine.make(
            connection: .connected(daemonVersion: "26.1"), welcome: nil, mismatch: nil, mismatchText: nil)
        #expect(line == .reconnecting)
        #expect(line.text == "Reconnecting…")
        #expect(line.note == nil)
    }

    @Test func everyNotConnectedStateReadsAsReconnecting() {
        let states: [DaemonStore.Connection] = [.connecting, .reconnecting(attempt: 2), .blocked(reason: "key changed"), .stopped]
        for connection in states {
            let line = MenuBarStatusLine.make(connection: connection, welcome: ("26.1", 60), mismatch: nil, mismatchText: nil)
            #expect(line == .reconnecting)
            #expect(line.note == nil)
        }
    }

    @Test func aMismatchShowsTheDaemonsVersionAndTheText() {
        let info = MismatchInfo(
            message: "needs 60", details: VersionMismatch(daemonVersion: "26.0", protocolVersion: 59))
        let line = MenuBarStatusLine.make(
            connection: .versionMismatch, welcome: nil, mismatch: info, mismatchText: "needs 60")
        #expect(line == .mismatch(version: "26.0", protocolVersion: 59, text: "needs 60"))
        #expect(line.text == "Daemon v26.0 · protocol 59")
        #expect(line.note == "needs 60")
    }

    @Test func aMismatchVersionWithAVIsNotDoubled() {
        let info = MismatchInfo(message: "m", details: VersionMismatch(daemonVersion: "v26.0", protocolVersion: 59))
        let line = MenuBarStatusLine.make(connection: .versionMismatch, welcome: nil, mismatch: info, mismatchText: "m")
        #expect(line.text == "Daemon v26.0 · protocol 59")
    }

    @Test func aMismatchFromAnOldDaemonHasNoVersionAndKeepsTheText() {
        let info = MismatchInfo(message: "old daemon", details: nil)
        let line = MenuBarStatusLine.make(
            connection: .versionMismatch, welcome: nil, mismatch: info, mismatchText: "old daemon")
        #expect(line == .mismatch(version: nil, protocolVersion: nil, text: "old daemon"))
        #expect(line.text == "Version mismatch")
        #expect(line.note == "old daemon")
    }

    @Test func aMismatchWithoutTextFallsBackToTheModelsDefault() {
        let line = MenuBarStatusLine.make(
            connection: .versionMismatch, welcome: nil, mismatch: nil, mismatchText: nil)
        #expect(line == .mismatch(
            version: nil, protocolVersion: nil, text: "The daemon runs a different version of Percolator."))
    }

    @Test func aMismatchUsesTheMessageWhenTheModelHasNoTextYet() {
        let info = MismatchInfo(message: "from store", details: nil)
        let line = MenuBarStatusLine.make(connection: .versionMismatch, welcome: nil, mismatch: info, mismatchText: nil)
        #expect(line == .mismatch(version: nil, protocolVersion: nil, text: "from store"))
    }
}
