import Foundation

/// The coverage run's profile settings, for fixed child environments. `diff-coverage.sh` builds every product with
/// profiling and points `LLVM_PROFILE_FILE` at its raw directory; a child spawned without it (an instrumented
/// `percolator-pty-helper`) creates `default.profraw` in its cwd at launch, which dirties a session's worktree (#421).
enum CoverageEnvironment {
    /// `LLVM_PROFILE_FILE` when this test process has it, else empty.
    static var passthrough: [String: String] {
        ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"].map { ["LLVM_PROFILE_FILE": $0] } ?? [:]
    }

    /// `base` plus the coverage settings (`base` wins on a clash).
    static func adding(to base: [String: String]) -> [String: String] {
        base.merging(passthrough) { mine, _ in mine }
    }
}
