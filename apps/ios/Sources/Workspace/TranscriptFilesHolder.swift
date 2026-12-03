import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// A view's `TranscriptFiles` (#479): file links and Open in Tab open the file's preview tab, pictures are read through
/// the daemon, thumbnails cached host-wide. The transcript compares it by identity, so one is kept per session (the agent
/// tab is kept across sessions, ADR 0016); `open` is the owner's latest, set each body pass. No quarantine (no Save… on
/// iOS) and no local `file:` opener (a host's paths aren't on this device).
@MainActor final class TranscriptFilesHolder {
    private var files: TranscriptFiles?
    var open: @MainActor (String) -> Void = { _ in }

    func files(for session: SessionID, scope: HostScope) -> TranscriptFiles {
        if let files, files.session == session { return files }
        let made = TranscriptFiles(
            session: session, thumbnails: scope.transcriptThumbnails,
            open: { [weak self] path in self?.open(path) },
            read: { [store = scope.store] path in try await store.readImageBytes(session: session, path: path) }
        )
        files = made
        return made
    }
}
