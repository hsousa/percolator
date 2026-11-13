import Foundation
import Testing
import PercolatorProtocol
import PercolatorClient
@testable import PercolatorCore

/// A preview tab's file model (#476) against a real daemon: it reads the file, reads it again when an editor saves it over
/// (an atomic rename), and shows a deletion over the last content. Caught `files.watch` keying a workspace file by a
/// directory-hinted URL (`spec.md/`), which no FSEvents path ever matched.
/// Three minutes, like `ProjectConfigWatcherTests`' real stream: fseventsd delays or drops changes under a loaded whole
/// Core run, and the saves below are retried until one lands (27 s alone on a busy Mac, past one minute in a whole run, #588).
@MainActor @Suite(.timeLimit(.minutes(3))) struct FilePreviewIntegrationTests {
    @Test func aPreviewFollowsSavesAndADeletionOfItsFile() async throws {
        let setup = try AgentDaemon()
        defer { setup.temp.remove() }
        let daemon = try await setup.start()
        let (client, session) = try await setup.connectWithSession()
        let docs = setup.folder.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appending(path: "spec.md")
        try "# Spec\n\nFirst draft\n".write(to: file, atomically: true, encoding: .utf8)

        let preview = FilePreviewSession(key: FilePreviewKey(session: session.id, path: "docs/spec.md"), source: { client })
        preview.start()
        #expect(await waitFor { @MainActor in preview.content != nil })
        #expect(preview.content == .text("# Spec\n\nFirst draft\n", truncated: false, size: 20))
        #expect(preview.phase == .live)

        // FSEvents may start a little after the watch answers: save until a change lands.
        var count = 0
        let changed = await waitFor { @MainActor in
            if preview.revision >= 2 { return true }
            count += 1
            if count % 30 == 1 { try? "# Spec\n\nSecond draft \(count)\n".write(to: file, atomically: true, encoding: .utf8) }
            return false
        }
        #expect(changed)
        if case .text(let text, _, _)? = preview.content { #expect(text.contains("Second draft")) }

        // Under a loaded full run FSEvents can drop a change outright (#563): recreate and remove again until it lands.
        try FileManager.default.removeItem(at: file)
        var waits = 0
        let deleted = await waitFor { @MainActor in
            if preview.isDeleted { return true }
            waits += 1
            if waits % 300 == 0 {
                try? "# Spec\n".write(to: file, atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(at: file)
            }
            return false
        }
        #expect(deleted)
        #expect(preview.content != nil)

        await preview.stop()
        await client.close()
        await daemon.stop()
    }
}
