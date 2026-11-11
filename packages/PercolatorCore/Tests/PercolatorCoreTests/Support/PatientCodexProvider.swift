@testable import PercolatorCore

extension CodexProvider {
    /// Codex for tests running `FakeCodex` (a zsh script a loaded machine may take seconds to start): the availability
    /// probes (`--version`, `app-server --help`) never time out before the test's time limit (#472). Tests of those
    /// timeouts set `versionTimeout` themselves.
    static var patient: CodexProvider {
        var provider = CodexProvider()
        provider.versionTimeout = TestTiming.beyondTheTimeLimit
        return provider
    }
}
