import Observation

/// Suspends until `condition` holds, re-checking whenever an observed property it reads changes.
@MainActor
func waitUntil(_ condition: @escaping @MainActor @Sendable () -> Bool) async {
    for await satisfied in Observations({ condition() }) where satisfied { return }
}
