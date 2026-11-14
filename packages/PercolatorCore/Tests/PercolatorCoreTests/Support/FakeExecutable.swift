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

    /// A failed syscall with its path and errno (#507: a bare `POSIXError` said only "Operation not permitted").
    struct Failure: Error, CustomStringConvertible {
        let call: String
        let path: String
        let source: String?
        let code: Int32

        /// Captures `errno` first: call right after the failing syscall, with literal/URL arguments only.
        init(_ call: StaticString, _ url: URL, from source: URL? = nil) {
            code = errno
            self.call = "\(call)"
            path = url.path
            self.source = source?.path
        }

        var description: String {
            "\(call) \(source.map { "\($0) -> " } ?? "")\(path): \(String(cString: strerror(code))) (errno \(code))"
        }
    }

    /// Makes `url` an executable `script` (replacing whatever is there; its directory is created).
    static func install(_ script: String, at url: URL) throws {
        try install(Data(script.utf8), at: url)
    }

    /// An executable that is the test's own file (one scan of its own), for a test that changes it in place: its mode or
    /// mtime (a chmod or touch of an `install`ed link would change every test's copy).
    static func installOwn(_ script: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if unlink(url.path) != 0, errno != ENOENT { throw Failure("unlink", url) }
        try write(Data(script.utf8), to: url, mode: 0o755)
    }

    /// `install` of raw bytes (a file the kernel can't run, say).
    static func install(_ contents: Data, at url: URL) throws {
        let master = try self.master(for: contents)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if unlink(url.path) != 0, errno != ENOENT { throw Failure("unlink", url) }
        guard link(master.path, url.path) != 0 else { return }
        // Another volume: a copy works, at the cost of its own scan.
        guard errno == EXDEV else { throw Failure("link", url, from: master) }
        try write(contents, to: url, mode: 0o755)
    }

    /// `install` as a symbolic link to the master, for an app-bundle executable (`Contents/MacOS/…`) that many concurrent
    /// tests link and run (#507): there `link(2)` of the master failed with EPERM in about half of the browser host suites'
    /// runs, in the startup burst while other tests were launching it (no log line; never in a serial repro).
    /// `symlink(2)` never touches the master; one scan still covers every rig. `$0` is `url`. A chmod or touch through
    /// `url` changes the master: `installOwn` for that.
    static func installSymlink(_ script: String, at url: URL) throws {
        let master = try self.master(for: Data(script.utf8))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if unlink(url.path) != 0, errno != ENOENT { throw Failure("unlink", url) }
        guard symlink(master.path, url.path) == 0 else { throw Failure("symlink", url, from: master) }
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
            guard rename(temporary.path, master.path) == 0 else { throw Failure("rename", master, from: temporary) }
            made.insert(digest)
            return master
        }
    }

    /// A new file through a CLOEXEC descriptor, closed before anyone can run it: a writable descriptor a concurrent spawn
    /// inherited would make every exec of the file fail with ETXTBSY.
    private static func write(_ contents: Data, to url: URL, mode: mode_t) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("open", url) }
        defer { close(fd) }
        try contents.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = Darwin.write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { throw Failure("write", url) }
                offset += written
            }
        }
        guard fchmod(fd, mode) == 0 else { throw Failure("fchmod", url) }
    }
}

/// Where test temp files go: `$PERCOLATOR_TEST_ROOT` (set by `scripts/test.sh`, one per package run, whose leftover
/// processes and files it removes after the run however it ended, #462), else this process's `fallback` root (else `/tmp`
/// if even that can't be made). Symlink-resolved.
enum TestRoot {
    static let url: URL = {
        if let root = ProcessInfo.processInfo.environment["PERCOLATOR_TEST_ROOT"], root.hasPrefix("/") {
            let url = URL(fileURLWithPath: root, isDirectory: true)
            if (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)) != nil {
                return url.resolvingSymlinksInPath()
            }
        }
        let tmp = URL(fileURLWithPath: "/tmp", isDirectory: true).resolvingSymlinksInPath()
        guard let root = try? fallback(in: tmp, pid: getpid(), isAlive: isAlive) else { return tmp }
        atexit { try? FileManager.default.removeItem(at: TestRoot.url) }
        return root.resolvingSymlinksInPath()
    }()

    /// The root of a run outside `scripts/test.sh` (plain `swift test`, Xcode): `<parent>/pct-<pid>`, removed at exit, so
    /// nothing a test leaves outlives the process (#607). Short: Unix socket paths under it must stay under 104 bytes.
    /// Roots of dead processes (a crash or kill skips `atexit`) are moved into this one (one rename each) and deleted on
    /// `TempDirTrash`'s thread, never the caller's (often a cooperative-pool thread); live ones and other names stay.
    static func fallback(in parent: URL, pid: Int32, isAlive: (Int32) -> Bool) throws -> URL {
        let root = parent.appending(path: "pct-\(pid)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where name.hasPrefix("pct-") {
            guard let other = Int32(name.dropFirst(4)), other != pid, !isAlive(other) else { continue }
            let swept = root.appending(path: "swept-\(name)", directoryHint: .isDirectory)
            guard rename(parent.appending(path: name).path, swept.path) == 0 else { continue }
            TempDirTrash.discard(swept)
        }
        return root
    }

    private static func isAlive(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
