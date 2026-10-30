import Foundation

enum TestTiming {
    /// The bound for "returned promptly rather than hanging", for a machine under load (the full package lane beside a
    /// UI-test VM). Every hang it is compared against is at least 30 s or unbounded (the test's one-minute time limit
    /// catches that), so it leaves room for a slow machine without hiding a regression.
    static let prompt: Duration = .seconds(15)
}
