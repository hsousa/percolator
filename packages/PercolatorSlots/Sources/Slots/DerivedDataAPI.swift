import Foundation
import SlotsClient

/// `xcslot derived-data delete --json` (#1221): reclaims the DerivedData of deleted checkouts, wherever they lived. A folder
/// is deleted only when its `info.plist` `WorkspacePath` lies inside the checkout (whole components): a folder without a
/// readable one is never touched. Blocking: off the cooperative pool.
public enum DerivedDataAPI {
    public enum Target: Sendable, Equatable {
        /// Every folder under the DerivedData root whose workspace is inside the path, and the registered ones of
        /// checkouts inside it (gone or not: the caller removed it or is removing it).
        case inside(String)
        /// The registered folders whose checkout is gone (`SimRegistry.worktreeIsGone`: unmounted volume or unreadable
        /// path = present).
        case gone
    }

    public struct Context: Sendable {
        public var registry: DerivedDataRegistry
        /// Xcode's DerivedData root.
        public var derivedDataRoot: String
        public var mayBeDirectory: @Sendable (String) -> Bool

        public init(
            registry: DerivedDataRegistry, derivedDataRoot: String,
            mayBeDirectory: @escaping @Sendable (String) -> Bool = SimRegistry.mayBeDirectory
        ) {
            self.registry = registry
            self.derivedDataRoot = derivedDataRoot
            self.mayBeDirectory = mayBeDirectory
        }
    }

    public static func delete(_ target: Target, context: Context) -> SlotsDerivedDataChanges {
        let entries = context.registry.entries()
        var changes = SlotsDerivedDataChanges()
        /// Folders whose entries go: deleted, missing, or holding another workspace.
        var forget: Set<String> = []
        var attempted: Set<String> = []
        func remove(_ folder: String) {
            guard attempted.insert(folder).inserted else { return }
            do {
                try FileManager.default.removeItem(atPath: folder)
                changes.deleted.append(folder)
                forget.insert(folder)
            } catch {
                changes.failed.append(.init(folder: folder, message: error.localizedDescription))
            }
        }
        /// Registered `entry`'s folder, when its workspace lies inside `checkout` (resolved). No readable plist (not written
        /// yet, unreadable): left alone, entry kept for a later pass.
        func handle(_ entry: DerivedDataRegistry.Entry, checkout: String) {
            if isMissing(entry.folder) { forget.insert(entry.folder) }
            guard let workspace = workspacePath(in: entry.folder) else { return }
            guard Ticket.path(resolved(workspace), isInside: checkout) else {
                forget.insert(entry.folder)
                return
            }
            remove(entry.folder)
        }
        switch target {
        case .inside(let path):
            let root = resolved(path)
            let children = (try? FileManager.default.contentsOfDirectory(atPath: context.derivedDataRoot)) ?? []
            for name in children.sorted() {
                let folder = (context.derivedDataRoot as NSString).appendingPathComponent(name)
                guard let workspace = workspacePath(in: folder), Ticket.path(resolved(workspace), isInside: root) else { continue }
                remove(folder)
            }
            for entry in entries where Ticket.path(resolved(entry.checkout), isInside: root) && !attempted.contains(entry.folder) {
                handle(entry, checkout: root)
            }
        case .gone:
            for entry in entries where SimRegistry.worktreeIsGone(entry.checkout, isDirectory: context.mayBeDirectory) {
                handle(entry, checkout: resolved(entry.checkout))
            }
        }
        // Only the entries read here: one a build recorded since stays. The folders are gone either way: an entry an
        // unwritable registry keeps is dropped by the next pass (missing).
        try? context.registry.remove(entries.filter { forget.contains($0.folder) })
        return changes
    }

    /// `--inside` of `/`, `home`, or a folder holding the DerivedData root or `home` would take every workspace.
    public static func refusesInside(_ path: String, home: String, derivedDataRoot: String) -> Bool {
        let target = resolved(path)
        return target == "/" || [resolved(home), resolved(derivedDataRoot)].contains { Ticket.path($0, isInside: target) }
    }

    /// Records the folder a queued `xcodebuild` builds in for `checkout`: only one Xcode names under the root, never a
    /// `-derivedDataPath` (it may be shared by checkouts). Fails open.
    public static func record(_ probe: BuildState.Probe?, checkout: String, context: Context, now: Date = Date()) {
        guard case .xcode(let folder, _)? = probe else { return }
        let standardized = URL(fileURLWithPath: folder).standardizedFileURL
        guard standardized.deletingLastPathComponent().path == URL(fileURLWithPath: context.derivedDataRoot).standardizedFileURL.path
        else { return }
        try? context.registry.record(folder: standardized.path, checkout: checkout, now: now)
    }

    /// The absolute `WorkspacePath` of a DerivedData folder's `info.plist`; nil when unreadable or relative.
    static func workspacePath(in folder: String) -> String? {
        let url = URL(fileURLWithPath: folder).appending(path: "info.plist")
        guard let data = StoreFiles.read(url, limit: StoreFiles.maxConfigBytes),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let path = plist["WorkspacePath"] as? String, path.hasPrefix("/") else { return nil }
        return path
    }

    /// `realpath` of the deepest existing ancestor plus the rest: one form for `/var/…` and `/private/var/…`, gone or not.
    static func resolved(_ path: String) -> String {
        var head = URL(fileURLWithPath: path).standardizedFileURL.path
        var tail: [String] = []
        while true {
            if let real = realpath(head, nil) {
                defer { free(real) }
                let base = String(cString: real)
                return tail.isEmpty ? base : (base == "/" ? "" : base) + "/" + tail.reversed().joined(separator: "/")
            }
            guard head != "/", !head.isEmpty else { return URL(fileURLWithPath: path).standardizedFileURL.path }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
        }
    }

    /// Only ENOENT/ENOTDIR: a folder `lstat` can't look at exists.
    private static func isMissing(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }
}
