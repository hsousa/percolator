import Darwin
import Foundation

/// The rebuildable caches a simulator piles up (#804, ADR 0017; `scripts/gc.sh`): `com.apple.coresymbolicationd` and
/// `PRBPosterExtensionDataStore`, found anywhere within 8 levels of its `data` folder. Blocking: call on `BlockingIO`.
enum SimulatorCaches {
    static let names: Set<String> = ["com.apple.coresymbolicationd", "PRBPosterExtensionDataStore"]
    static let maxDepth = 8

    /// The cache folders of the simulator whose device folder is `device`, never reached through a symbolic link.
    static func folders(inDevice device: URL) -> [String] {
        let data = device.appending(path: "data", directoryHint: .isDirectory).path
        var found: [String] = []
        let stream = data.withCString { pointer -> UnsafeMutablePointer<FTS>? in
            let paths: [UnsafeMutablePointer<CChar>?] = [strdup(pointer), nil]
            defer { free(paths[0]) }
            return paths.withUnsafeBufferPointer { fts_open(UnsafeMutablePointer(mutating: $0.baseAddress), FTS_PHYSICAL | FTS_NOCHDIR, nil) }
        }
        guard let stream else { return [] }
        defer { fts_close(stream) }
        while let entry = fts_read(stream) {
            guard Int32(entry.pointee.fts_info) == FTS_D else { continue }
            let level = Int(entry.pointee.fts_level)
            let path = String(cString: entry.pointee.fts_path)
            if level > 0, names.contains((path as NSString).lastPathComponent) {
                found.append(path)
                fts_set(stream, entry, FTS_SKIP)
            } else if level >= maxDepth {
                fts_set(stream, entry, FTS_SKIP)
            }
        }
        return found.sorted()
    }
}
