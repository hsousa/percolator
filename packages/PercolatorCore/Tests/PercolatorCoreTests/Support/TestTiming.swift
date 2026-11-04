import Foundation

enum TestTiming {
    /// The bound for "returned promptly rather than hanging", for a machine under load (the full package lane beside a
    /// UI-test VM). Every hang it is compared against is at least 30 s or unbounded (the test's one-minute time limit
    /// catches that), so it leaves room for a slow machine without hiding a regression.
    static let prompt: Duration = .seconds(15)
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
