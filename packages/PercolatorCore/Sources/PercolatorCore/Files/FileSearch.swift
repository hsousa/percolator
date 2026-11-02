import Foundation

/// `files.search`'s matching: file names (not folders), case-insensitive, best tier first.
enum FileSearch {
    /// A non-git walk stops after this many entries (files and folders seen).
    static let maxWalkEntries = 20_000

    /// Name starts with `query`, then name contains it, then the path contains it; Finder order within a tier.
    static func rank(_ paths: [String], query: String) -> [String] {
        tiers(paths, query: query).flatMap { sorted($0) }
    }

    /// Finder order; names that compare equal (`a1`/`a01`, case variants) fall back to byte order so the result is stable.
    static func sorted(_ paths: [String]) -> [String] {
        paths.sorted { lhs, rhs in
            switch lhs.localizedStandardCompare(rhs) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: lhs.utf8.lexicographicallyPrecedes(rhs.utf8)
            }
        }
    }

    /// The matching paths split into the three tiers, each unsorted (callers sort a tier only when they reach it).
    static func tiers(_ paths: [String], query: String) -> [[String]] {
        var tiers: [[String]] = [[], [], []]
        for path in paths {
            let name = path.split(separator: "/").last.map(String.init) ?? path
            if name.range(of: query, options: [.caseInsensitive, .anchored]) != nil {
                tiers[0].append(path)
            } else if name.range(of: query, options: .caseInsensitive) != nil {
                tiers[1].append(path)
            } else if path.range(of: query, options: .caseInsensitive) != nil {
                tiers[2].append(path)
            }
        }
        return tiers
    }

    /// Workspace-relative file paths, breadth first from `root`: hidden folders skipped (dotfiles kept), symlinks never
    /// followed (listed as files), unreadable folders skipped, stopping after `limit` entries.
    static func walk(_ root: URL, limit: Int) -> [String] {
        var queue = [""]
        var head = 0
        var seen = 0
        var files: [String] = []
        while head < queue.count, seen < limit {
            let dir = queue[head]
            head += 1
            let url = dir.isEmpty ? root : root.appending(path: dir, directoryHint: .isDirectory)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { continue }
            for name in names.sorted() {
                guard seen < limit else { break }
                seen += 1
                let relative = dir.isEmpty ? name : "\(dir)/\(name)"
                var info = stat()
                guard lstat(url.appending(path: name).path, &info) == 0 else { continue }
                if (info.st_mode & S_IFMT) == S_IFDIR {
                    if !name.hasPrefix(".") { queue.append(relative) }
                } else {
                    files.append(relative)
                }
            }
        }
        return files
    }
}
