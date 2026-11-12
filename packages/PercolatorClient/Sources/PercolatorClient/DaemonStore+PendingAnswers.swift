import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// The one answer rule for a pending approval list (site approvals #321, person approvals #492): the row leaves
    /// `list` at once; a failed `send` puts it back where it was, except `notFound` (answered first elsewhere, expired,
    /// asker gone), when a `resolved` for it arrived meanwhile (`resolved`), or when the link changed (`adopt` reset the
    /// list and the new link's replay decided what is still pending). `answering` holds the ids in flight whose row this
    /// removed; the list's `resolved` handler records an id in `resolved` while it is in `answering`.
    func answerPending<Row: Identifiable>(
        _ id: String, in list: ReferenceWritableKeyPath<DaemonStore, [Row]>,
        answering: ReferenceWritableKeyPath<DaemonStore, Set<String>>,
        resolved: ReferenceWritableKeyPath<DaemonStore, Set<String>>,
        send: () async throws -> Response
    ) async throws where Row.ID == String {
        let index = self[keyPath: list].firstIndex { $0.id == id }
        let removed = index.map { self[keyPath: list].remove(at: $0) }
        let generation = linkGeneration
        if removed != nil {
            self[keyPath: answering].insert(id)
            self[keyPath: resolved].remove(id)
        }
        defer {
            if removed != nil {
                self[keyPath: answering].remove(id)
                self[keyPath: resolved].remove(id)
            }
        }
        do {
            guard case .accepted = try await send() else { throw ClientError.unexpectedResponse }
        } catch {
            if let removed, (error as? ProtocolError)?.code != .notFound, generation == linkGeneration,
               !self[keyPath: resolved].contains(id), !self[keyPath: list].contains(where: { $0.id == id }) {
                self[keyPath: list].insert(removed, at: min(index ?? 0, self[keyPath: list].count))
            }
            throw error
        }
    }
}
