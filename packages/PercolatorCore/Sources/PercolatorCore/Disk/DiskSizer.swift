import Darwin
import Foundation

/// Allocated size of a file tree (#804): `st_blocks` of every entry reached with `lstat` (`fts` physical walk, never
/// through a symbolic link: a link counts as itself), each hard-linked inode once. Blocking: call on `BlockingIO`.
enum DiskSizer {
    /// Bytes `path` takes on disk; 0 when it can't be read. `skipNestedCheckouts`: a folder below `path` holding a `.git`
    /// entry (another checkout) is left out with everything in it.
    static func allocatedBytes(of path: String, skipNestedCheckouts: Bool = false) -> Int64 {
        var total: Int64 = 0
        var seenLinks = Set<HardLink>()
        let stream = path.withCString { pointer -> UnsafeMutablePointer<FTS>? in
            let paths: [UnsafeMutablePointer<CChar>?] = [strdup(pointer), nil]
            defer { free(paths[0]) }
            return paths.withUnsafeBufferPointer { buffer in
                fts_open(UnsafeMutablePointer(mutating: buffer.baseAddress), FTS_PHYSICAL | FTS_NOCHDIR, nil)
            }
        }
        guard let stream else { return 0 }
        defer { fts_close(stream) }
        while let entry = fts_read(stream) {
            let info = Int32(entry.pointee.fts_info)
            // Post-order visits, unreadable folders and failed stats add nothing (their pre-order visit, if any, did).
            guard info != FTS_DP, info != FTS_NS, info != FTS_ERR, let stats = entry.pointee.fts_statp?.pointee else { continue }
            if info == FTS_D, skipNestedCheckouts, entry.pointee.fts_level > FTS_ROOTLEVEL,
               holdsGit(String(cString: entry.pointee.fts_path)) {
                fts_set(stream, entry, FTS_SKIP)
                continue
            }
            if (stats.st_mode & S_IFMT) != S_IFDIR, stats.st_nlink > 1,
               !seenLinks.insert(HardLink(device: stats.st_dev, inode: stats.st_ino)).inserted {
                continue
            }
            total += Int64(stats.st_blocks) * 512
        }
        return total
    }

    private struct HardLink: Hashable {
        var device: dev_t
        var inode: ino_t
    }

    private static func holdsGit(_ folder: String) -> Bool {
        var info = stat()
        return lstat(folder + "/.git", &info) == 0
    }
}
