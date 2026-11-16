import Foundation

/// Lets a `TerminalSession`'s main-actor loop run until `condition` holds (up to 5 s; the assertion after it reports a
/// miss). Polls with short sleeps: the loop is driven by streams the test feeds, not by a clock.
@MainActor
func settleTerminal(_ condition: @MainActor () -> Bool) async {
    for _ in 0 ..< 500 where !condition() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
}
