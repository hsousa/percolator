import Foundation
import PercolatorProtocol
import SlotsClient
import Synchronization

/// What a checkout's entitlements say it uses (#1322): the services verified features need go on by default (ADR 0059,
/// #1517), the others are suggestions. Scans `*.entitlements` under the checkout (no hidden folders, build output or
/// dependencies; bounded depth, count and size), whatever their target or platform.
enum SimulatorEntitlementScan {
    /// Entitlement key (or key prefix ending in `-`) -> the service id it needs and the app feature it stands for, from the
    /// feature table (#1365): one map for both. Then entitlements of features never checked on a slimmed device: they still
    /// suggest their subgroup, naming no feature.
    static let needs: [(key: String, id: String, feature: String?, turnsOn: Bool)] = SlotsSimServices.features.flatMap { feature in
        feature.entitlements.flatMap { key in
            feature.services.map { (key: key, id: $0, feature: Optional(feature.id), turnsOn: !feature.suggestOnly) }
        }
    } + [
        (key: "com.apple.developer.carplay-", id: "connectivity.carplay", feature: nil, turnsOn: false),
        (key: "com.apple.developer.on-demand-install-capable", id: "apps.clips", feature: nil, turnsOn: false),
    ]

    /// One entitlements file: its path under the checkout, the keys it grants, and what it looked like when read.
    struct File: Sendable, Equatable {
        /// nil `stamp` = missing. Any difference means read it again.
        struct Stamp: Sendable, Equatable {
            var modified: Date?
            var size: Int?
            var inode: UInt64?
        }

        var path: String
        var keys: [String]
        var stamp: Stamp?
    }

    /// What a scan found, by file path.
    struct Found: Sendable, Equatable {
        var files: [File] = []

        /// Per service id a verified feature's entitlement needs, the first file's.
        var turnedOn: [String: SimulatorServicesState.Entitlement] {
            var on: [String: SimulatorServicesState.Entitlement] = [:]
            for file in files {
                for need in needs where need.turnsOn && on[need.id] == nil {
                    if let key = need.key.granted(by: file.keys) { on[need.id] = .init(key: key, file: file.path) }
                }
            }
            return on
        }
    }

    static let skippedFolders: Set<String> = ["DerivedData", "build", "Build", "node_modules", "Pods", "Carthage"]
    static let maxDepth = 8
    static let maxEntries = 20_000
    static let maxFileBytes = 256 * 1024

    /// Suggestions from `found`, by file then id; only ids `off` lists (a running one needs nothing).
    static func suggestions(_ found: Found, off: [String]) -> [SimulatorServicesState.Suggestion] {
        let off = Set(off)
        var suggestions: [SimulatorServicesState.Suggestion] = []
        for file in found.files {
            var seen: Set<String> = []
            for need in needs where off.contains(need.id) && !seen.contains(need.id) {
                guard let key = need.key.granted(by: file.keys) else { continue }
                seen.insert(need.id)
                suggestions.append(SimulatorServicesState.Suggestion(id: need.id, entitlement: key, file: file.path, feature: need.feature))
            }
        }
        return suggestions
    }

    /// Nothing for the home folder or one above it: walking Desktop, Documents or Downloads makes macOS ask the person.
    static func scan(checkout: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Found {
        guard !home.canonicalized.pathComponents.starts(with: checkout.canonicalized.pathComponents) else { return Found() }
        return Found(files: entitlementFiles(under: checkout).map { url in
            read(String(url.path.dropFirst(checkout.path.count).drop { $0 == "/" }), in: checkout)
        })
    }

    /// The files of `found` whose stamp moved, read again; a missing one stays listed (granting nothing), so it counts
    /// again once it is back (a branch switched and switched back). Never finds a new file.
    static func refreshed(_ found: Found, checkout: URL) -> Found {
        Found(files: found.files.map { file in
            stamp(checkout.appending(path: file.path)) == file.stamp ? file : read(file.path, in: checkout)
        })
    }

    /// Unreadable grants nothing. Stamped before the read: a write in between is read again next time.
    private static func read(_ path: String, in checkout: URL) -> File {
        let url = checkout.appending(path: path)
        let stamp = stamp(url)
        return File(path: path, keys: stamp == nil ? [] : entitlementKeys(url) ?? [], stamp: stamp)
    }

    /// nil = no regular file there (a symbolic link is never followed).
    private static func stamp(_ url: URL) -> File.Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return File.Stamp(
            modified: attributes[.modificationDate] as? Date, size: attributes[.size] as? Int,
            inode: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
    }

    /// The entitlement keys `file` grants (a value that is false, empty or absent grants nothing); nil = unreadable.
    static func entitlementKeys(_ file: URL) -> [String]? {
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, size <= maxFileBytes,
              let data = try? Data(contentsOf: file),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist.compactMap { key, value in
            switch value {
            case let flag as Bool: flag ? key : nil
            case let list as [Any]: list.isEmpty ? nil : key
            case let text as String: text.isEmpty ? nil : key
            default: key
            }
        }.sorted()
    }

    /// `*.entitlements` regular files under `root`, sorted; never follows a symbolic link.
    static func entitlementFiles(under root: URL) -> [URL] {
        var found: [URL] = []
        var visited = 0
        var queue: [(URL, Int)] = [(root, 0)]
        var next = 0
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
        while next < queue.count, visited < maxEntries {
            let (folder, depth) = queue[next]
            next += 1
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { continue }
            for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                visited += 1
                guard visited <= maxEntries else { break }
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }
                if values?.isDirectory == true {
                    let name = child.lastPathComponent
                    if depth + 1 < maxDepth, !skippedFolders.contains(name), !name.hasSuffix(".xcassets") { queue.append((child, depth + 1)) }
                } else if values?.isRegularFile == true, child.pathExtension == "entitlements" {
                    found.append(child)
                }
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}

private extension String {
    /// This entitlement key, or the first of `keys` it is a prefix of (ending in `-`).
    func granted(by keys: [String]) -> String? {
        hasSuffix("-") ? keys.first { $0.hasPrefix(self) } : keys.contains(self) ? self : nil
    }
}

/// Each checkout's last scan (#1517): `full` walks the checkout; `known` only looks at the files the last one found, for
/// the 60 s look over every open checkout. Blocking: call off the cooperative pool.
final class SimulatorEntitlements: Sendable {
    enum Look: Sendable {
        case full, known
    }

    private struct Entry {
        var found: SimulatorEntitlementScan.Found
        /// Which full scan it comes from.
        var scan: Int
    }

    private let state = Mutex<(entries: [String: Entry], scans: Int)>(([:], 0))

    func found(in checkout: URL, look: Look) -> SimulatorEntitlementScan.Found {
        let root = checkout.canonicalized
        if look == .known, let entry = state.withLock({ $0.entries[root.path] }) {
            let found = SimulatorEntitlementScan.refreshed(entry.found, checkout: root)
            state.withLock { state in
                // A full scan that finished meanwhile knows more files.
                if state.entries[root.path]?.scan == entry.scan { state.entries[root.path]?.found = found }
            }
            return found
        }
        let scan = state.withLock { state in
            state.scans += 1
            return state.scans
        }
        let found = SimulatorEntitlementScan.scan(checkout: root)
        state.withLock { state in
            // The scan that started last wins.
            if (state.entries[root.path]?.scan ?? 0) < scan { state.entries[root.path] = Entry(found: found, scan: scan) }
        }
        return found
    }

    /// Forgets every checkout but `checkouts` (canonical paths).
    func keep(only checkouts: Set<String>) {
        state.withLock { state in state.entries = state.entries.filter { checkouts.contains($0.key) } }
    }
}
