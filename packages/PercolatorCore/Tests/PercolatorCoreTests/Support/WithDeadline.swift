import Foundation
import Testing

/// Runs `body` with a deadline: past `limit` it records an issue and runs `unpark` (for example closing a client whose
/// event stream `body` is parked on: a parked iterator ignores task cancellation), so a regression fails fast instead of
/// hanging the run (continuations ignore the suite time limit). `body`'s result is returned either way.
func withDeadline<T>(
    _ what: String,
    limit: Duration = .seconds(120),
    _ body: () async throws -> T,
    unpark: @escaping @Sendable () async -> Void
) async rethrows -> T {
    let timer = Task {
        try await Task.sleep(for: limit)
        Issue.record("\(what): not done within \(limit)")
        await unpark()
    }
    defer { timer.cancel() }
    return try await body()
}
