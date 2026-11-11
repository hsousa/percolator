@testable import PercolatorCore

extension CodexProvider {
    /// Codex for tests running `FakeCodex` (a zsh script a loaded machine may take seconds to start): the availability
    /// probes (`--version`, `app-server --help`, #472) and the short-lived history servers (rebuild, adoption lookup,
    /// resume check, mirror; 30 s by default, #496) never time out before the test's time limit. Tests of those timeouts
    /// set `versionTimeout` or `historyTimeout` (with a `ManualClock` as `historyClock`) themselves.
    static var patient: CodexProvider {
        var provider = CodexProvider()
        provider.versionTimeout = TestTiming.beyondTheTimeLimit
        provider.historyTimeout = TestTiming.beyondTheTimeLimit
        return provider
    }
}
