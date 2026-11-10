import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI

/// The Pair a device sheet's create / cancel / close logic. The invitation itself lives in `DaemonStore`.
///
/// Creating runs in a task the flow owns, not the view's: view teardown cancels a `.task`, and `DaemonClient` drops the
/// answer of a cancelled request while the daemon has already opened the invitation (5 minutes). Once closed, a late
/// answer is cancelled at once; `close` waits for any create still running, and when a create never answered it
/// re-reads the status and cancels the invitation found there. Every way out of the sheet calls `close` (idempotent).
@MainActor @Observable
final class PairingFlow {
    private(set) var isCreating = false
    private(set) var createError: String?
    private(set) var isClosed = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var unanswered = false
    @ObservationIgnored private var creating: Task<Void, Never>?
    @ObservationIgnored private var closing: Task<Void, Never>?

    /// The first invitation, once per sheet (a second appearance doesn't replace the code).
    @discardableResult
    func start(store: DaemonStore) -> Task<Void, Never>? {
        guard !started else { return creating }
        started = true
        return create(store: store)
    }

    /// A new invitation (New code replaces the open one). Nil when closed or one is already being made.
    @discardableResult
    func create(store: DaemonStore) -> Task<Void, Never>? {
        guard !isClosed, !isCreating else { return nil }
        isCreating = true
        createError = nil
        unanswered = true
        let task = Task { [self] in
            do {
                let invitation = try await store.createInvitation()
                unanswered = false
                // The sheet went away while this was in flight: nobody will show or use it.
                if isClosed { try? await store.cancelInvitation(invitation.id) }
            } catch {
                if !isClosed { createError = ErrorMessage.text(for: error) }
            }
            isCreating = false
        }
        creating = task
        return task
    }

    /// The sheet went away by any route: cancel what is open (`notFound` means it ended on the host already) and
    /// forget how the last one ended.
    @discardableResult
    func close(store: DaemonStore) -> Task<Void, Never> {
        if let closing { return closing }
        isClosed = true
        store.dismissInvitationResult()
        let pending = creating
        let task = Task { [self] in
            await pending?.value
            // A create that never answered may still have opened one on the host: ask it.
            if unanswered { try? await store.refreshRemote() }
            unanswered = false
            guard let id = store.invitation?.id else { return }
            try? await store.cancelInvitation(id)
        }
        closing = task
        return task
    }
}
