import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The demo home's transcript gallery (`scripts/demo-sidebar.sh`).
@Suite(.timeLimit(.minutes(1))) struct DemoTranscriptSeedTests {
    static let host = HostID(rawValue: "demo")

    @Test func everySampleIsASessionWithItsTranscript() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url)
        try paths.createDirectories()
        let store = StateStore(paths: paths, hub: EventHub())
        let hub = ConversationHub()
        let folder = temp.url.appending(path: "demo").path
        try await DemoTranscriptSeed.apply(to: store, hub: hub, host: Self.host, folder: folder)
        try await DemoTranscriptSeed.apply(to: store, hub: hub, host: Self.host, folder: folder)

        let project = try #require(await store.projects.first)
        let sessions = await store.sessions(in: project.id)
        #expect(sessions.count == TranscriptGallerySamples.samples(now: .now).count)
        let conversations = sessions.compactMap(\.agents.first).map { hub.conversation($0.id) }
        #expect(conversations.allSatisfy { !$0.items.isEmpty })
        #expect(conversations.contains { $0.compaction != nil })
        #expect(conversations.contains { $0.queue != nil })
        #expect(conversations.contains { !$0.toolActivity.isEmpty })
        #expect(conversations.flatMap(\.pendingRequests).count == 2)
        // Every sample is a session of its name, so the gallery's keys (PercolatorUI `TranscriptGallery`) show in the app.
        #expect(Set(sessions.map(\.name)) == Set(TranscriptGallerySamples.samples(now: .now).map(\.name)))
    }
}
