import Darwin
import Foundation

/// Finds `percolator-pty-helper`, the tiny executable `PTYProcess` spawns to give a terminal's program a controlling
/// terminal (macOS assigns one only through `TIOCSCTTY`, which `posix_spawn` can't issue; see the helper's main.swift).
///
/// It ships next to `percolatord`: `Contents/Helpers` in the app (`Scripts/embed-daemon.sh` builds, copies and signs
/// both), the SwiftPM bin directory under `swift build`/`swift run`/`swift test`. So it is looked for next to the running
/// executable, then next to the image holding this code, or, when that image is inside an `.xctest` bundle (package
/// tests), next to the bundle. Missing, terminals fail to start with `ManagedProcessError.spawnHelperMissing`: running
/// a program without a controlling terminal would only hide the problem (no ^C, no SIGWINCH).
enum PTYSpawnHelper {
    static let name = "percolator-pty-helper"

    /// Resolved once per process.
    static let url: URL? = locate(in: candidateDirectories())

    static func locate(in directories: [URL]) -> URL? {
        directories.lazy.map { $0.appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func candidateDirectories() -> [URL] {
        var directories: [URL] = []
        // The executable's own path, not `Bundle.main` (inside an app's Contents/Helpers that may be the app).
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        if _NSGetExecutablePath(&buffer, &size) == 0 {
            let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            directories.append(URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent())
        }
        var info = Dl_info()
        if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
            let image = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
            directories.append(image.deletingLastPathComponent())
            if let bundle = sequence(first: image, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() }).first(where: { $0.pathExtension == "xctest" }) {
                directories.append(bundle.deletingLastPathComponent())
            }
        }
        return directories
    }
}
