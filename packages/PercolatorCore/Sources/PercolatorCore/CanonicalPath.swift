import Foundation

extension URL {
    /// The canonical directory URL via realpath(3), matching what git and `realpath` report
    /// (Foundation's `resolvingSymlinksInPath()` strips `/private` on macOS and disagrees).
    /// A path that doesn't exist yet is canonicalized through its deepest existing ancestor.
    public var canonicalized: URL {
        var remainder: [String] = []
        var current = URL(fileURLWithPath: path).standardizedFileURL
        while true {
            if let resolved = realpath(current.path, nil) {
                defer { free(resolved) }
                var result = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
                for component in remainder.reversed() {
                    result.append(path: component, directoryHint: .inferFromPath)
                }
                return result
            }
            let parent = current.deletingLastPathComponent()
            guard parent.path != current.path else { return self }
            remainder.append(current.lastPathComponent)
            current = parent
        }
    }
}
