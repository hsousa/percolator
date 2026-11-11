import Foundation
import Synchronization
import Testing

/// Collects terminal output and lets a test wait for text to appear. Matches are sequential: each `waitFor` consumes
/// the output up to the end of its match. A wait fails the test (it never hangs) on timeout or end of stream; the timeout
/// is a sleep racing the positive wait.
final class TerminalProbe: Sendable {
    private struct State {
        var unread = ""
        /// Everything ever received, for tests that need to look back.
        var transcript = ""
        var finished = false
        var expired = false
        /// Bumped on every change a waiter cares about, so a wake-up that lands before it suspends isn't lost.
        var version = 0
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = Mutex(State())

    /// Pass as the terminal's output callback.
    var sink: @Sendable (Data) -> Void {
        { [self] data in
            change {
                let text = String(decoding: data, as: UTF8.self)
                $0.unread += text
                $0.transcript += text
            }
        }
    }

    /// Everything received so far, whether or not a wait has consumed it.
    var transcript: String { state.withLock { $0.transcript } }

    /// Ends the stream; pending and later waits fail instead of hanging.
    func finish() { change { $0.finished = true } }

    private func change(_ mutate: (inout State) -> Void) {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            mutate(&state)
            state.version += 1
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }

    @discardableResult
    func waitFor(_ text: String, timeout: Duration = .seconds(30), sourceLocation: SourceLocation = #_sourceLocation) async -> Bool {
        state.withLock { $0.expired = false }
        let found = await withTaskGroup(of: Bool.self) { group in
            group.addTask { await self.read(until: text) }
            group.addTask {
                try? await Task.sleep(for: timeout)
                self.change { $0.expired = true }
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        if !found {
            let unread = state.withLock { $0.unread }
            Issue.record("terminal output never contained \(text.debugDescription); unread: \(unread.debugDescription)", sourceLocation: sourceLocation)
        }
        return found
    }

    private func read(until text: String) async -> Bool {
        while true {
            enum Step { case found, over, wait(Int) }
            let step = state.withLock { state -> Step in
                if let range = state.unread.range(of: text) {
                    state.unread.removeSubrange(state.unread.startIndex ..< range.upperBound)
                    return .found
                }
                if state.finished || state.expired { return .over }
                return .wait(state.version)
            }
            switch step {
            case .found: return true
            case .over: return false
            case let .wait(version):
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let changed = state.withLock { state -> Bool in
                        if state.version != version { return true }
                        state.waiter = continuation
                        return false
                    }
                    if changed { continuation.resume() }
                }
            }
        }
    }

    /// Polls `condition` until it holds; false on timeout. For state that has no stream to wait on.
    static func eventually(timeout: Duration = .seconds(30), _ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now >= deadline || Task.isCancelled { return false }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return false }
        }
        return true
    }

    /// `eventually` for a condition that has to await (an actor's state).
    static func eventually(timeout: Duration = .seconds(30), _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !(await condition()) {
            if ContinuousClock.now >= deadline || Task.isCancelled { return false }
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return false }
        }
        return true
    }
}
