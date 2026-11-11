import Darwin
import Foundation
@testable import Slots
import Synchronization

/// A fresh store root under the temp dir, removed when the last reference goes (each test's suite instance).
final class TempRoot: Sendable {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory.appending(path: "slots-tests-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    func ticketsDir(_ pool: String = "xcode") -> URL { url.appending(path: "pools/\(pool)/tickets") }

    func ticketFiles(_ pool: String = "xcode") -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: ticketsDir(pool).path)) ?? []).sorted()
    }

    /// Writes `contents` as `pools/<pool>/tickets/<name>`, creating directories.
    @discardableResult
    func writeTicket(_ name: String, _ contents: Data, pool: String = "xcode") -> URL {
        try! FileManager.default.createDirectory(at: ticketsDir(pool), withIntermediateDirectories: true)
        // Like enqueue: pools have a `.lock`.
        let lock = ticketsDir(pool).deletingLastPathComponent().appending(path: ".lock")
        if !FileManager.default.fileExists(atPath: lock.path) { FileManager.default.createFile(atPath: lock.path, contents: nil) }
        let file = ticketsDir(pool).appending(path: name)
        try! contents.write(to: file)
        return file
    }
}

/// Holds `flock(LOCK_EX)` on a file through its own open file description, like another `xcslot` process would.
final class ForeignHolder {
    let fd: Int32

    init(_ url: URL) {
        fd = open(url.path, O_RDONLY | O_CLOEXEC)
        precondition(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0, "could not lock \(url.path)")
    }

    func crash() { close(fd) }
}

func isLockedElsewhere(_ url: URL) -> Bool {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return flock(fd, LOCK_EX | LOCK_NB) != 0
}

final class Counter: Sendable {
    private let state = Mutex(0)
    func increment() { state.withLock { $0 += 1 } }
    var value: Int { state.withLock { $0 } }
}

/// Polls `condition` until true or `seconds` pass.
func eventually(within seconds: Double = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if condition() { return true }
        do { try await Task.sleep(for: .milliseconds(20)) } catch { break }
    }
    return condition()
}

let testIdentity = WorkspaceIdentity(project: "proj", worktree: "/r/main")

/// Failure-message helper: what opening and `flock(LOCK_EX|LOCK_NB)`-ing `url` does right now (the lock is released again).
func probeLock(_ url: URL) -> String {
    let fd = open(url.path, O_RDONLY | O_CLOEXEC)
    guard fd >= 0 else { return "open errno \(errno)" }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 { return "free" }
    return "flock errno \(errno)"
}
