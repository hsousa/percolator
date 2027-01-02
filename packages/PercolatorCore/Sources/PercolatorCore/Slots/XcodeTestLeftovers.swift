import Darwin
import Foundation
import os

/// What `xcodebuild` test runs leave that names no checkout (ADR 0079), deleted by age whoever ran them:
/// - `test-session-systemlogs-*.logarchive` in `/private/var/tmp` (UI tests, ~300 MB each), after a day;
/// - DerivedData folders holding only logs and results (an `-xctestrun` run without `-derivedDataPath` makes a new one
///   each time, with no `info.plist`), after three days.
/// Blocking: call off the cooperative pool.
enum XcodeTestLeftovers {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "disk")
    static let logsFolder = URL(fileURLWithPath: "/private/var/tmp", isDirectory: true)
    static let logArchiveAge: TimeInterval = 86_400
    static let resultsAge: TimeInterval = 3 * 86_400

    /// The deleted paths.
    static func sweep(derivedData: URL, logs: URL?, now: Date) -> [String] {
        let archives = logs.map { folder in
            children(of: folder).filter { isLogArchive($0.lastPathComponent) && isOld($0, age: logArchiveAge, now: now) }
        } ?? []
        let results = children(of: derivedData).filter { holdsOnlyResults($0, now: now) }
        return (archives + results).compactMap { folder in
            do {
                try FileManager.default.removeItem(at: folder)
                return folder.path
            } catch {
                logger.error("Couldn't delete \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    private static func isLogArchive(_ name: String) -> Bool {
        name.hasPrefix("test-session-systemlogs-") && name.hasSuffix(".logarchive")
    }

    /// `<name>-<28 letters>` (Xcode's own naming), only `Logs` and `TestResults` in it, nothing directly in those or in
    /// `Logs/*` changed within `resultsAge`. An `info.plist`, `Build` or anything else keeps it.
    private static func holdsOnlyResults(_ folder: URL, now: Date) -> Bool {
        guard let hash = folder.lastPathComponent.split(separator: "-").last, hash.count == 28,
              hash.utf8.allSatisfy({ (UInt8(ascii: "a")...UInt8(ascii: "z")).contains($0) }),
              folder.lastPathComponent.count > 29, isOld(folder, age: resultsAge, now: now) else { return false }
        let parts = children(of: folder).filter { $0.lastPathComponent != ".DS_Store" }
        guard !parts.isEmpty, parts.allSatisfy({ ["Logs", "TestResults"].contains($0.lastPathComponent) }) else { return false }
        let inner = parts.flatMap { [$0] + children(of: $0) }
        return (inner + inner.flatMap(children)).allSatisfy { modified($0).map { now.timeIntervalSince($0) > resultsAge } ?? false }
    }

    /// A folder of this user's (never a link), untouched for `age`.
    private static func isOld(_ folder: URL, age: TimeInterval, now: Date) -> Bool {
        var info = stat()
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
              let modified = modified(folder) else { return false }
        return now.timeIntervalSince(modified) > age
    }

    private static func modified(_ url: URL) -> Date? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec))
    }

    private static func children(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted().map { folder.appending(path: $0) }
    }
}
