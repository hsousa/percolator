import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct DaemonShutdownRemoteTests {
    @Test func aPairedRemoteDeviceCannotStopTheDaemon() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        for restart in [false, true] {
            guard case .failure(let error) = try await remote.request(.daemonShutdown(DaemonShutdownParams(restart: restart))) else {
                Issue.record("expected a refusal"); continue
            }
            #expect(error.code == .invalidRequest)
            #expect(error.message == "daemon.shutdown is only accepted from this Mac")
        }
        #expect(!(await f.handler.methods).contains("daemon.shutdown"))
        await f.finish()
    }

    @Test func theStoppingNoticeIsForLocalConnectionsOnly() async throws {
        #expect(DaemonServer.isLocalOnly(.daemonStopping(DaemonStopping(restart: false))))
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        await f.store.publishNotice(.daemonStopping(DaemonStopping(restart: false)))
        await f.store.publishNotice(.accountsUpdated([]))
        #expect(try await local.event() == .daemonStopping(DaemonStopping(restart: false)))
        #expect(try await remote.event() == .accountsUpdated([]))
        await f.finish()
    }
}
