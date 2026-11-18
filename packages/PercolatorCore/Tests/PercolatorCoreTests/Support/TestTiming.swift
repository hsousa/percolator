import Foundation

// Copies in every test target that waits (kept identical by `ManualClockSyncTests`: edit all). The sanctioned waits of
// `WallClockWaitGuardTests` (#774): no test polls or bounds against a wall-clock deadline of its own.

enum TestTiming {
    /// The bound for "returned promptly rather than hanging", for a machine under load (the full package lane beside a
    /// UI-test VM). Every hang it is compared against is at least 30 s or unbounded (the test's one-minute time limit
    /// catches that), so it leaves room for a slow machine without hiding a regression.
    static let prompt: Duration = .seconds(15)

    /// A production timeout or grace a test isn't about: longer than any suite's time limit, so a fake that a loaded
    /// machine starts slowly is never cut off, and a wait that does run this long fails at the limit instead (#472).
    static let beyondTheTimeLimit: Duration = .seconds(600)
}

/// Re-checks `condition` (every `interval`) until it holds. No wall-clock deadline: a condition that only needs
/// scheduling must not fail because a loaded machine was slow (#381). The test's `.timeLimit` bounds it: once the task
/// is cancelled it returns the condition's last answer. Never use it to assert that something does NOT happen
/// (`staysFalse(for:)`). Runs on the caller's actor, so a main-actor test's condition reads its state directly.
/// A condition that costs something each round (spawns a process, dials a connection) passes a longer `interval`.
func waitFor(
    every interval: Duration = .milliseconds(10), isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool
) async rethrows -> Bool {
    while true {
        if try await condition() { return true }
        do { try await Task.sleep(for: interval) } catch { return try await condition() }
    }
}

/// Whether `condition` stayed false for all of `window`: the one wait with a wall-clock deadline, for asserting that
/// something does NOT happen. A loaded machine can only make it pass (never a flake); keep `window` short, since every
/// passing run pays it in full.
func staysFalse(
    for window: Duration, isolation: isolated (any Actor)? = #isolation, _ condition: () async throws -> Bool
) async rethrows -> Bool {
    let deadline = ContinuousClock.now + window
    while ContinuousClock.now < deadline {
        if try await condition() { return false }
        do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
    }
    return try await !condition()
}

/// The first `count` elements of `stream`, or nil when they don't all arrive within `timeout` (or it ends first): a
/// broken push fails at the deadline instead of hanging until the test's time limit. Consumes the stream.
func firstElements<Element: Sendable>(_ count: Int, of stream: AsyncStream<Element>, within timeout: Duration = TestTiming.prompt) async -> [Element]? {
    await withTaskGroup(of: [Element]?.self) { group in
        group.addTask {
            var collected: [Element] = []
            for await element in stream {
                collected.append(element)
                if collected.count == count { return collected }
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let winner = await group.next() ?? nil
        group.cancelAll()
        return winner
    }
}
