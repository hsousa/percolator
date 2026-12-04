import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// #1259: a daemon launchd started from an updater's unpacked copy (deleted afterwards) says so in its local welcome, so
/// the app restarts it from the installed bundle.
@Suite(.timeLimit(.minutes(1))) struct StaleExecutableTests {
    static let installed = "/Applications/Percolator.app/Contents/Helpers/percolatord"
    static let unpacked = "/Users/p/Library/Caches/com.butitworks.percolator/org.sparkle-project.Sparkle/Installation/AbC/dEf/Percolator.app/Contents/Helpers/percolatord"

    @Test func anInstalledExecutableThatExistsIsNotStale() {
        #expect(!ExecutableHealth.isStale(path: Self.installed, exists: { _ in true }))
        // Built trees and `swift run` are never stale while their file is there.
        #expect(!ExecutableHealth.isStale(path: "/Users/p/Code/percolator/.build/debug/percolatord", exists: { _ in true }))
    }

    @Test func aDeletedExecutableIsStale() {
        #expect(ExecutableHealth.isStale(path: Self.installed, exists: { _ in false }))
    }

    /// Only launchd restarts a daemon that exits for a restart, and launchd runs the one inside an app: a deleted
    /// `swift run` build is never reported (asking it to restart would leave no daemon).
    @Test func aDeletedExecutableOutsideAnAppIsNotStale() {
        #expect(!ExecutableHealth.isStale(path: "/Users/p/Code/percolator/.build/debug/percolatord", exists: { _ in false }))
    }

    @Test func anExecutableInsideTheUpdatersUnpackedCopyIsStaleEvenWhileItExists() {
        #expect(ExecutableHealth.isStale(path: Self.unpacked, exists: { _ in true }))
    }

    @Test func anUnknownPathIsNotStale() {
        #expect(!ExecutableHealth.isStale(path: nil, exists: { _ in false }))
        #expect(!ExecutableHealth.isStale(path: "", exists: { _ in false }))
    }

    @Test func theRunningTestExecutableIsNotStale() {
        #expect(!ExecutableHealth.runningIsStale())
    }

    private func handler(_ f: ManagerFixture, stale: Bool) -> RequestHandler {
        let gate = VersionGate(daemonVersion: "test", protocolVersion: ProtocolVersion.current, staleExecutable: { stale })
        return RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: gate)
    }

    private func welcome(_ handler: RequestHandler, _ hello: Hello) async -> Welcome? {
        guard case let .welcome(welcome) = await handler.handle(.hello(hello)) else { return nil }
        return welcome
    }

    @Test func aLocalWelcomeFlagsAStaleExecutable() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let local = Hello(protocolVersion: ProtocolVersion.current, clientKind: .mac, transport: "local")
        #expect(await welcome(handler(f, stale: true), local)?.staleExecutable == true)
        #expect(await welcome(handler(f, stale: false), local)?.staleExecutable == nil)
    }

    @Test func remoteUnstampedAndToolWelcomesNeverCarryTheFlag() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let h = handler(f, stale: true)
        for transport in ["remote", nil] as [String?] {
            let hello = Hello(protocolVersion: ProtocolVersion.current, clientKind: .ios, transport: transport)
            #expect(await welcome(h, hello)?.staleExecutable == nil, "transport \(String(describing: transport))")
        }
        let tool = Hello(protocolVersion: ProtocolVersion.current, clientKind: .tool, transport: "local")
        #expect(await welcome(h, tool)?.staleExecutable == nil)
    }
}
