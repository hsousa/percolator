import Foundation

/// Lets a `TerminalSession`'s main-actor loop run until `condition` holds (the test's time limit bounds it; the
/// assertion after it reports a miss). Polls: the loop is driven by streams the test feeds, not by a clock.
@MainActor
func settleTerminal(_ condition: @MainActor () -> Bool) async {
    _ = await waitFor(condition)
}
