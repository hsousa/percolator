import CryptoKit
import Darwin
import Foundation
import Synchronization

/// Every test-made executable (#460). macOS scans each NEW executable file before it may run (syspolicyd: Gatekeeper with
/// an online notarization check, ~0.2 s; Developer Tools access doesn't skip it), one at a time; under load (thousands of
/// fresh scripts per minute from several test runs) some scans never answer and the process sits at `_dyld_start` for
/// good. A scan sticks to the file (inode), so `install` writes each distinct script once per test process as a
/// read-only master and hard-links it at the test's path: same path, `$0` and directory for the test, one scan per run.
/// Per-test data goes in arguments, environment or files beside the link, never in the script text.
enum FakeExecutable {
    /// `<test root>/fakes-<pid>`: masters by SHA-256 of their text. Removed when the test process exits normally (else
    /// with the run's temp root, `scripts/test.sh`).
    static let masters: URL = {
        let url = TestRoot.url.appending(path: "fakes-\(getpid())", directoryHint: .isDirectory)
        atexit { try? FileManager.default.removeItem(at: FakeExecutable.masters) }
        return url
    }()

    private static let made = Mutex<Set<String>>([])

    /// Makes `url` an executable `script` (replacing whatever is there; its directory is created).
    static func install(_ script: String, at url: URL) throws {
        try install(Data(script.utf8), at: url)
    }

    /// An executable that is the test's own file (one scan of its own), for a test that changes it in place: its mode or
    /// mtime (a chmod or touch of an `install`ed link would change every test's copy).
    static func installOwn(_ script: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if unlink(url.path) != 0, errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try write(Data(script.utf8), to: url, mode: 0o755)
    }

    /// `install` of raw bytes (a file the kernel can't run, say).
    static func install(_ contents: Data, at url: URL) throws {
        let master = try self.master(for: contents)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if unlink(url.path) != 0, errno != ENOENT { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        guard link(master.path, url.path) != 0 else { return }
        // Another volume: a copy works, at the cost of its own scan.
        guard errno == EXDEV else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        try write(contents, to: url, mode: 0o755)
    }

    private static func master(for contents: Data) throws -> URL {
        let digest = SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
        let master = masters.appending(path: digest)
        return try made.withLock { made in
            if made.contains(digest) { return master }
            try FileManager.default.createDirectory(at: masters, withIntermediateDirectories: true)
            let temporary = masters.appending(path: "\(digest).\(UUID().uuidString)")
            // Read-only: an in-place write through any link would change every test's copy.
            try write(contents, to: temporary, mode: 0o555)
            guard rename(temporary.path, master.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
            made.insert(digest)
            return master
        }
    }

    /// A new file through a CLOEXEC descriptor, closed before anyone can run it: a writable descriptor a concurrent spawn
    /// inherited would make every exec of the file fail with ETXTBSY.
    private static func write(_ contents: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        try contents.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                offset += written
            }
        }
        guard fchmod(fd, mode) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}

/// Where test temp files go: `$PERCOLATOR_TEST_ROOT` (set by `scripts/test.sh`, one per package run, whose leftover
/// processes and files it removes after the run however it ended, #462), else `/tmp`. Symlink-resolved.
enum TestRoot {
    static var url: URL { resolved.url }

    /// True when this run uses its own root (`scripts/test.sh` set a usable one).
    static var isRunScoped: Bool { resolved.scoped }

    private static let resolved: (url: URL, scoped: Bool) = {
        if let root = ProcessInfo.processInfo.environment["PERCOLATOR_TEST_ROOT"], root.hasPrefix("/") {
            let url = URL(fileURLWithPath: root, isDirectory: true)
            if (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil {
                return (url.resolvingSymlinksInPath(), true)
            }
        }
        return (URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath(), false)
    }()
}
