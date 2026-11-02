import Foundation
import PercolatorProtocol

/// One folder's entries, one `lstat` (plus a `stat` for symlinks) each. Shared by `host.browse` and the Files tab.
struct DirectoryLister: Sendable {
    struct Entry: Equatable, Sendable {
        var name: String
        /// Symlinks to folders count as folders.
        var isDirectory: Bool
        var isSymlink: Bool
        /// Files only.
        var size: Int64?
        /// Folders: listable (`R_OK | X_OK`); files: readable; broken symlinks: false.
        var isReadable: Bool
    }

    func list(_ url: URL, foldersOnly: Bool, includeHidden: Bool) throws -> [Entry] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: url.path)
        } catch {
            throw Self.protocolError(for: error, path: url.path)
        }
        var entries: [Entry] = []
        for name in names where includeHidden || !name.hasPrefix(".") {
            let path = (url.path as NSString).appendingPathComponent(name)
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            let isSymlink = (info.st_mode & S_IFMT) == S_IFLNK
            if isSymlink, stat(path, &info) != 0 {
                if !foldersOnly { entries.append(Entry(name: name, isDirectory: false, isSymlink: true, size: nil, isReadable: false)) }
                continue
            }
            let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
            if foldersOnly, !isDirectory { continue }
            let isReadable = access(path, isDirectory ? (R_OK | X_OK) : R_OK) == 0
            entries.append(Entry(
                name: name, isDirectory: isDirectory, isSymlink: isSymlink, size: isDirectory ? nil : Int64(info.st_size), isReadable: isReadable
            ))
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func protocolError(for error: any Error, path: String) -> ProtocolError {
        let nsError = error as NSError
        let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError
        let posix = underlying?.domain == NSPOSIXErrorDomain ? underlying?.code : nil
        let isCocoa = nsError.domain == NSCocoaErrorDomain
        if (isCocoa && nsError.code == NSFileReadNoPermissionError) || posix == Int(EACCES) || posix == Int(EPERM) {
            return ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        }
        if posix == Int(ENOTDIR) || (nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOTDIR)) {
            return ProtocolError(code: .invalidRequest, message: "Not a folder: \(path)")
        }
        if (isCocoa && nsError.code == NSFileReadNoSuchFileError) || posix == Int(ENOENT) {
            return ProtocolError(code: .notFound, message: "No such folder: \(path)")
        }
        return ProtocolError(code: .internalError, message: "Couldn't list \(path): \(nsError.localizedDescription)")
    }
}
