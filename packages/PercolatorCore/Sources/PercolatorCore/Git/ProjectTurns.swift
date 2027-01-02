/// Clones (`ProjectCloner`) and creations (`ProjectCreator`) claim a folder in turns, so two never both find it empty: the
/// one that failed would remove what the other put there. Shared by both.
actor ProjectTurns {
    private var last: Task<Void, Never>?

    /// Runs `body` once the turns before it ended. It goes on when the caller is cancelled.
    func take<Value: Sendable>(_ body: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = last
        let turn = Task {
            await previous?.value
            return try await body()
        }
        last = Task { _ = try? await turn.value }
        return try await turn.value
    }

    /// Returns once every turn taken so far ended.
    func ended() async { await last?.value }
}
