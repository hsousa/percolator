import Foundation

/// A `claude` on `PATH` that only has to be found: a daemon refuses to create a session for a provider whose binary it
/// can't find (`providerUnavailable`), so tests that never prompt still need one. It exits at once if anything runs it.
enum StubClaude {
    /// Makes `<directory>/stub-claude-bin/claude` and returns a `PATH` with that folder before `/usr/bin:/bin`.
    static func path(in directory: URL) throws -> String {
        let bin = directory.appending(path: "stub-claude-bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let claude = bin.appending(path: "claude")
        try FakeExecutable.install("#!/bin/sh\nexit 1\n", at: claude)
        return "\(bin.path):/usr/bin:/bin"
    }

    /// A daemon environment with a stub `claude` on `PATH` (one per test process), for daemons whose tests don't care which
    /// claude they find. Injected, it answers at once: no login-shell capture runs, so none lands as a `providers` event in
    /// the middle of a test's event sequence.
    static let environment: @Sendable () async -> [String: String] = { shared }

    private static let shared: [String: String] = {
        let directory = TestRoot.url.appending(path: "percolator-stub-claude-\(getpid())", directoryHint: .isDirectory)
        // A temp xcslot store as the daemon's "old shared" one (ADR 0030): its cut-over import never reads this Mac's real
        // one. The daemon's own store is under its home.
        return [
            "PATH": (try? path(in: directory)) ?? "/usr/bin:/bin", "HOME": NSHomeDirectory(),
            "XCSLOT_HOME": directory.appending(path: "xcslot").path,
        ]
    }()
}
