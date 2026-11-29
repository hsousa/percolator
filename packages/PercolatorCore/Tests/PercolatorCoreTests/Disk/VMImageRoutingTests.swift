import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `vmImage.*` through the daemon and the request handler (#1045).
@Suite(.timeLimit(.minutes(1))) struct VMImageRoutingTests {
    private static let script = #"""
        #!/bin/sh
        if [ "$1" = watch ]; then
            printf '%s\n' '{"api":1,"kind":"status","pools":[]}' '{"api":1,"kind":"screenRun","at":"2027-01-15T08:00:00Z"}'
            exec sleep 30
        fi
        printf '{"tart":true,"images":[],"current":false,"currentBuild":"27A1"}'
        """#

    private static let requests: [Request] = [
        .vmImageStatus, .vmImageSetup(VMImageSetupParams()), .vmImageCancel, .vmImageDelete(VMImageDeleteParams(build: "27A1")),
    ]

    @Test func theDaemonAnswersStatusAndTheWelcomeCarriesIt() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let xcslot = temp.url.appending(path: "xcslot")
        try FakeExecutable.install(Self.script, at: xcslot)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let home = temp.url.path
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home, "XCSLOT_HOME": home + "/xc"] },
            terminalShell: shell.executable, registry: ProcessGroupRegistry(), xcslotBinary: xcslot
        )
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        let expected = VMImageState(tart: true, images: [], currentBuild: "27A1")
        #expect(try await client.request(.vmImageStatus) == .vmImage(expected))
        let (second, welcome) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        #expect(welcome.snapshot.vmImage == expected)
        await client.close()
        await second.close()
        await daemon.stop()
    }

    @Test func withoutXcslotTheyAreRefused() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test
        )
        for request in Self.requests {
            guard case .failure(let error) = await handler.handle(request) else {
                Issue.record("\(request.method) answered")
                continue
            }
            #expect(error.code == .invalidRequest)
        }
        await f.terminals.shutdown()
    }

    /// The bundled `watch`'s screen run reaches clients as `vmImage.screenRunAt` (the Mac's one-time notice).
    @Test func aWatchedScreenRunReachesTheClients() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let xcslot = temp.url.appending(path: "xcslot")
        try FakeExecutable.install(Self.script, at: xcslot)
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let home = temp.url.path
        let shellDirectory = temp.url.appending(path: "shell", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shellDirectory, withIntermediateDirectories: true)
        let shell = try FakeShell(directory: shellDirectory)
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: { ["PATH": "/usr/bin:/bin", "HOME": home] },
            terminalShell: shell.executable, registry: ProcessGroupRegistry(), xcslotBinary: xcslot
        )
        try await daemon.start()
        let (client, _) = try await DaemonClient.connect(socketPath: paths.socket, clientKind: .test)
        _ = try await client.followSlots()
        let expected = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(await waitFor {
            guard case .vmImage(let state)? = try? await client.request(.vmImageStatus) else { return false }
            return state.screenRunAt == expected
        })
        await client.close()
        await daemon.stop()
    }

    @Test func aToolMayNotTouchThem() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let xcslot = f.temp.url.appending(path: "xcslot")
        try FakeExecutable.install(Self.script, at: xcslot)
        let setup = VMImageSetup(binary: xcslot, environment: { ["PATH": "/usr/bin:/bin"] }, publish: { _ in })
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test,
            vmImages: setup
        )
        let session = try await f.rootSession(named: "mine")
        let scope = ToolScope(sessionID: session.id, agentID: try #require(session.agents.first?.id))
        for request in Self.requests {
            let response = await handler.handle(request, connection: UUID(), isRemote: false, scope: scope)
            #expect(response == .failure(ToolScope.denied(request)))
        }
        #expect(!scope.admits(.vmImageUpdated(VMImageState())))
        await setup.stop()
        await f.terminals.shutdown()
    }
}
