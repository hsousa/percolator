import Darwin
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

// Issue #175 end to end: a client adds a host from the daemon's invitation link (`HostsStore.addHost(link:)`, the real
// `RemoteConnector` over a loopback WebSocket + Noise) and pairs without a pairing code.

private struct InvitedHome {
    let temp: TempDir
    let paths: PercolatorPaths

    init() throws {
        temp = try TempDir()
        paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createRoot()
        try Data(#"{"remote": {"enabled": true, "bind": ["127.0.0.1"], "port": 0}}"#.utf8).write(to: paths.configFile)
    }

    func daemon() async throws -> Daemon {
        let daemon = try await Daemon(paths: paths, version: "test", environment: { [:] }, terminalShell: nil, registry: ProcessGroupRegistry())
        try await daemon.start()
        return daemon
    }

    func local() async throws -> DaemonClient {
        try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test).client
    }

    /// A client device of its own (hosts file, secrets and so device key), named `name`.
    @MainActor
    func client(_ name: String) -> HostsStore {
        let secrets = InMemorySecretStore()
        return HostsStore(
            local: SocketConnector(socket: paths.socket, clientKind: .test),
            registry: HostRegistry(file: temp.url.appending(path: "\(name)/hosts.json"), secrets: secrets),
            identity: DeviceIdentity(secrets: secrets), deviceName: name, backoff: Backoff(initial: .milliseconds(50), maximum: .milliseconds(200))
        )
    }
}

private func invite(_ local: DaemonClient) async throws -> PairingLink {
    guard case .invitation(let invitation) = try await local.request(.invitationCreate) else { throw ClientError.unexpectedResponse }
    return try PairingLink.parse(invitation.link)
}

private func devices(_ local: DaemonClient) async throws -> [Device] {
    guard case .devices(let devices) = try await local.request(.deviceList) else { throw ClientError.unexpectedResponse }
    return devices
}

/// A loopback port nothing listens on (bound, then closed): dialling it is refused.
private func deadPort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EBADF) }
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_port = 0
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let bound = withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
            bind(fd, address, length) == 0 && getsockname(fd, address, &length) == 0
        }
    }
    guard bound else { throw POSIXError(.EADDRNOTAVAIL) }
    return UInt16(bigEndian: address.sin_port)
}

@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<1000 {
        if condition() { return true }
        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
    }
    return condition()
}

@MainActor
private func isBlocked(_ store: DaemonStore) -> Bool {
    if case .blocked = store.connection { return true }
    return false
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct InvitationClientIntegrationTests {
    @Test func aLinkPairsWithoutACodeAndCanOnlyBeUsedOnce() async throws {
        let home = try InvitedHome()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        let local = try await home.local()
        let link = try await invite(local)

        // Join: the key is pinned at add time and a welcome pairs; no pairing request reaches the host's person.
        let laptop = home.client("Laptop")
        let added = try laptop.addHost(link: link)
        let id = try #require(added.remote?.id)
        #expect(laptop.registry.host(id)?.pinnedHostKey == link.hostKey.base64EncodedString())
        #expect(await eventually { added.status == .connected })
        #expect(try await devices(local).map(\.name) == ["Laptop"])
        #expect(laptop.registry.host(id)?.lastGoodURL == URL(string: try #require(link.urls.first)))
        #expect(await daemon.remoteStatus.pendingPairing == nil)

        // The same link from another device: used, blocked with that status, and no retry.
        let phone = home.client("Phone")
        let reused = try phone.addHost(link: link)
        #expect(await eventually { isBlocked(reused.store) })
        #expect(reused.status == .invitationUsed)
        #expect(reused.store.blockingError as? RemoteInvitationError == .used)
        try await Task.sleep(for: .milliseconds(300))
        #expect(isBlocked(reused.store))
        #expect(!reused.store.isRunning)
        #expect(try await devices(local).map(\.name) == ["Laptop"])

        await laptop.stopAll()
        await phone.stopAll()
        await local.close()
        await daemon.stop()
    }

    @Test func aDeadFirstRouteFallsThroughToTheLiveOneWhichIsRememberedFirst() async throws {
        let home = try InvitedHome()
        defer { home.temp.remove() }
        let daemon = try await home.daemon()
        let local = try await home.local()
        var link = try await invite(local)
        let live = try #require(link.urls.first)
        let dead = "ws://127.0.0.1:\(try deadPort())"
        link.urls = [dead, live]

        let laptop = home.client("Laptop")
        let added = try laptop.addHost(link: link)
        let id = try #require(added.remote?.id)
        #expect(await eventually { added.status == .connected })
        #expect(try await devices(local).map(\.name) == ["Laptop"])
        let host = try #require(laptop.registry.host(id))
        #expect(host.urls.map(\.absoluteString) == [dead, live])
        #expect(host.lastGoodURL?.absoluteString == live)
        #expect(host.routes.map(\.absoluteString) == [live, dead])

        await laptop.stopAll()
        await local.close()
        await daemon.stop()
    }
}
