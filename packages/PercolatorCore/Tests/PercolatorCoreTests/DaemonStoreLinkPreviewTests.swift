import Foundation
import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorCore

private struct StubPreviewProvider: LinkPreviewProvider {
    func preview(for url: URL) async throws -> LinkPreview? {
        guard url.host == "known.example" else { return nil }
        return LinkPreview(url: url.absoluteString, kind: .generic, title: "Known", fetchedAt: Date(timeIntervalSince1970: 0))
    }
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct DaemonStoreLinkPreviewTests {
    @Test(.timeLimit(.minutes(1)))
    func linkPreviewRoundTripsThroughARealDaemonAndSurfacesPreviewUnavailable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let daemon = try await Daemon(
            paths: paths, version: "test", environment: StubClaude.environment, terminalShell: nil, registry: ProcessGroupRegistry(),
            linkPreviews: LinkPreviewService(providers: [StubPreviewProvider()])
        )
        try await daemon.start()
        defer { await daemon.stop() }
        let store = DaemonStore(connector: SocketConnector(socket: paths.socket, clientKind: .test), backoff: Backoff(initial: .milliseconds(20), maximum: .milliseconds(100)))
        defer { await store.stop() }
        store.start()
        await waitUntil { if case .connected = store.connection { true } else { false } }

        let preview = try await store.linkPreview(URL(string: "https://known.example/a")!)
        #expect(preview.title == "Known")
        #expect(preview.url == "https://known.example/a")

        do {
            _ = try await store.linkPreview(URL(string: "https://other.example/a")!)
            Issue.record("expected previewUnavailable")
        } catch let error as ProtocolError {
            #expect(error.code == .previewUnavailable)
        }
    }
}
