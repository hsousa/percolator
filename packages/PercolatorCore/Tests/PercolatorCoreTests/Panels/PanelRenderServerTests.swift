import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Which connections `DaemonServer` lets draw panel pictures, and the round trip through a real socket and `DaemonClient`
/// (#1427, ADR 0052): a person's Mac app that says `drawsPanels`; never an unverified, helper or tool connection.
@Suite(.timeLimit(.minutes(1))) struct PanelRenderServerTests {
    typealias Verifier = PersonConnectionTests.FakeVerifier

    /// Answers every hello with a welcome, `panel.render.answer` through its renderers, anything else `accepted`; records
    /// each request's connection.
    actor Handler: RequestHandling {
        nonisolated let panelRenderers: PanelRenderers?
        private(set) var connections: [UUID] = []

        init(renderers: PanelRenderers) { panelRenderers = renderers }

        func handle(_ request: Request) async -> Response {
            guard case .hello = request else { return .accepted }
            return .welcome(Welcome(
                protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "t"),
                snapshot: Snapshot(projects: [], sessions: []), seq: 0))
        }

        func handle(_ request: Request, connection: UUID) async -> Response {
            connections.append(connection)
            guard case .panelRenderAnswer(let params) = request else { return await handle(request) }
            do {
                try await panelRenderers?.answer(params, from: connection)
                return .accepted
            } catch {
                return .failure(error)
            }
        }
    }

    struct Rig {
        let temp: TempDir
        let socket: URL
        let server: DaemonServer
        let handler: Handler
        let renderers: PanelRenderers

        init() async throws {
            temp = try TempDir()
            socket = temp.url.appending(path: "d.sock")
            renderers = PanelRenderers(clock: ManualClock())
            handler = Handler(renderers: renderers)
            let tickets = Set((0..<4).map { PanelRenderServerTests.ticket($0) })
            server = DaemonServer(
                socketPath: socket, handler: handler, hub: EventHub(), toolTokens: nil,
                persons: PersonConnections(verifier: Verifier(tickets)))
            try await server.start()
        }

        func stop() async {
            await server.stop()
            temp.remove()
        }

        /// Connects and returns the client and its connection id (from one request).
        func connect(
            ticket: String?, kind: ClientKind = .mac, draw: PanelPictures.Draw?
        ) async throws -> (DaemonClient, UUID) {
            let (client, _) = try await DaemonClient.connect(
                socketPath: socket, clientKind: kind, personTicket: ticket, panelDrawer: draw)
            let before = await handler.connections.count
            _ = try await client.request(.accountList)
            let connections = await handler.connections
            try #require(connections.count == before + 1)
            return (client, connections[before])
        }
    }

    static func ticket(_ index: Int) -> String {
        String(repeating: String(format: "%02x", index + 1), count: PersonTicket.hexLength / 2)
    }

    static let draws: PanelPictures.Draw = { render in
        PanelRenderAnswerParams(token: render.token, png: PanelRenderersTests.png + Data("\(render.width)x\(render.height)".utf8))
    }

    @Test func aVerifiedMacThatDrawsAnswersThroughTheSocket() async throws {
        let rig = try await Rig()
        let (client, id) = try await rig.connect(ticket: Self.ticket(0), draw: Self.draws)
        #expect(await rig.renderers.chosen() == id)
        let result = await rig.renderers.picture(
            of: try PanelRenderersTests.tree(), state: nil, request: PanelPictureRequest(width: 300, height: 400))
        #expect(result == .success(PanelRenderersTests.png + Data("300x400".utf8)))
        await client.close()
        await rig.stop()
    }

    @Test func aHandlerWithoutPanelsHasNoRenderers() {
        #expect(PersonConnectionTests.HelloRecorder().panelRenderers == nil)
    }

    @Test func unverifiedHelperAndToolConnectionsNeverDraw() async throws {
        let rig = try await Rig()
        let (unverified, _) = try await rig.connect(ticket: nil, draw: Self.draws)
        let (helper, _) = try await rig.connect(ticket: Self.ticket(1), draw: nil)
        let (phone, _) = try await rig.connect(ticket: Self.ticket(2), kind: .ios, draw: Self.draws)
        #expect(await rig.renderers.isEmpty)
        #expect(await rig.renderers.picture(of: try PanelRenderersTests.tree(), state: nil, request: PanelPictureRequest()) == .failure(.noMac))
        for client in [unverified, helper, phone] { await client.close() }
        await rig.stop()
    }

    @Test func theMostRecentlyHeardMacDrawsAndOneLeavingFailsItsAskAtOnce() async throws {
        let rig = try await Rig()
        let started = Mutex(false)
        let (held, release) = AsyncStream.makeStream(of: Void.self)
        defer { release.finish() }
        // Doesn't answer until the test ends: the ask stays open until the connection goes.
        let hangs: PanelPictures.Draw = { render in
            started.withLock { $0 = true }
            for await _ in held {}
            return PanelRenderAnswerParams(token: render.token, error: "late")
        }
        let (first, firstID) = try await rig.connect(ticket: Self.ticket(0), draw: hangs)
        let (second, secondID) = try await rig.connect(ticket: Self.ticket(1), draw: Self.draws)
        #expect(await rig.renderers.chosen() == secondID)
        _ = try await first.request(.accountList)
        #expect(await rig.renderers.chosen() == firstID)
        let tree = try PanelRenderersTests.tree()
        let ask = Task { await rig.renderers.picture(of: tree, state: nil, request: PanelPictureRequest()) }
        #expect(await waitFor { started.withLock { $0 } })
        await first.close()
        #expect(await ask.value == .failure(.disconnected))
        #expect(await rig.renderers.chosen() == secondID)
        await second.close()
        await rig.stop()
    }
}
