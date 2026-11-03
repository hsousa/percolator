import Foundation

/// Finds `percolator-pty-helper`, the tiny executable `PTYProcess` spawns to give a terminal's program a controlling
/// terminal (macOS assigns one only through `TIOCSCTTY`, which `posix_spawn` can't issue; see the helper's main.swift).
///
/// It ships next to `percolatord`: `Contents/Helpers` in the app (`Scripts/embed-daemon.sh` builds, copies and signs
/// both), the SwiftPM bin directory under `swift build`/`swift run`/`swift test`. So it is looked for next to the running
/// executable or image (`BundledExecutable`). Missing, terminals fail to start with
/// `ManagedProcessError.spawnHelperMissing`: running a program without a controlling terminal would only hide the problem
/// (no ^C, no SIGWINCH).
enum PTYSpawnHelper {
    static let name = "percolator-pty-helper"

    /// Resolved once per process (`BundledExecutable`).
    static let url: URL? = BundledExecutable.locate(name)
}
