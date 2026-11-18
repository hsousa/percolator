import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Paired devices and host settings (#307): `host.setSetting` reaches the handler from a remote connection, the
/// `host.settings` event reaches remote connections, and a remote `remote.configure` that disables remote access closes
/// the caller's own connection cleanly.
@Suite(.timeLimit(.minutes(1))) struct RemoteHostSettingsTests {
    @Test func pairedDeviceMaySetAHostSetting() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let response = try await remote.request(.hostSetSetting(HostSettingParams(key: HostSettingKey.xcslotShims, value: .bool(false))))
        #expect(response == .accepted)
        #expect(await f.handler.methods.contains("host.setSetting"))
        await f.finish()
    }

    @Test func hostSettingsEventReachesRemoteConnections() async throws {
        let f = try await RemoteFixture()
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        let local = try await f.local()
        await f.store.setHostSettings(HostSettingsWireSample.value)
        #expect(try await remote.event(includingDevices: false) == .hostSettingsUpdated(HostSettingsWireSample.value))
        #expect(try await local.event(includingDevices: false) == .hostSettingsUpdated(HostSettingsWireSample.value))
        await f.finish()
    }

    /// Remote AGENTS.md: a change that closes remote connections closes the caller's too. The daemon applies it (config
    /// written, listener stopped), the caller's connection just ends, and local connections keep working.
    @Test func remoteDisableClosesTheCallersConnection() async throws {
        let f = try await RemoteFixture(listening: nil, port: 0)
        let made = MadeListeners()
        let listener = f.attachListener(made: made)
        await listener.start()
        let port = try #require(await listener.boundPorts.first)
        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (peer, _) = try await dialRemote(port: port, key: key)
        try await peer.hello()
        let local = try await f.local()
        try await peer.send(.remoteConfigure(RemoteConfigureParams(enabled: false)))
        // Whatever arrives first (the answer, a status or devices event), the connection then ends.
        var envelopes = 0
        while await peer.next() != nil { envelopes += 1 }
        #expect(envelopes < 16)
        #expect(await pollUntil { !f.remote.current.enabled })
        #expect(try f.storedRemote()?["enabled"] as? Bool == false)
        // The caller's connection closes before the listener stops (#622): wait for the release, don't race it.
        #expect(await pollUntil { made.all.map(\.isReleased) == [true] })
        #expect(await pollUntil { f.server.connectedDeviceIDs().isEmpty })
        guard case .devices = try await local.request(.deviceList) else {
            Issue.record("local connection stopped answering")
            await listener.stop()
            await f.finish()
            return
        }
        await listener.stop()
        await f.finish()
    }
}
