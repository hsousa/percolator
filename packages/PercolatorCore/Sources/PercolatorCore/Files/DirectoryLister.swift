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

    /// The Files tab's listing (#226): `url` opened with `O_NOFOLLOW_ANY`, so a symlink swapped into any component since
    /// `Confinement` resolved it fails (ELOOP → `notFound`) instead of listing a folder outside the workspace; entries
    /// enumerated from that descriptor and `fstatat(AT_SYMLINK_NOFOLLOW)`, never by path. Symlinks are leaves (not
    /// followed: `isDirectory` false, no size, `isReadable` false). Hidden entries included. `host.browse` keeps `list`.
    func listConfined(_ url: URL) throws -> [Entry] {
        let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw Self.protocolError(errno: errno, path: url.path) }
        guard let dir = fdopendir(fd) else {
            let code = errno
            close(fd)
            throw Self.protocolError(errno: code, path: url.path)
        }
        defer { closedir(dir) }
        var entries: [Entry] = []
        while let item = readdir(dir) {
            let length = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: item.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            guard name != ".", name != ".." else { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { continue }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK {
                entries.append(Entry(name: name, isDirectory: false, isSymlink: true, size: nil, isReadable: false))
                continue
            }
            let isDirectory = type == S_IFDIR
            let isReadable = faccessat(fd, name, isDirectory ? (R_OK | X_OK) : R_OK, AT_SYMLINK_NOFOLLOW) == 0
            entries.append(Entry(
                name: name, isDirectory: isDirectory, isSymlink: false, size: isDirectory ? nil : Int64(info.st_size), isReadable: isReadable
            ))
        }
        return entries.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// `listConfined`'s `open` failures: ELOOP (a symlink in some component) reads as gone, like `files.read`.
    static func protocolError(errno code: Int32, path: String) -> ProtocolError {
        switch code {
        case EACCES, EPERM: ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        case ENOTDIR: ProtocolError(code: .invalidRequest, message: "Not a folder: \(path)")
        case ENOENT, ELOOP: ProtocolError(code: .notFound, message: "No such folder: \(path)")
        default: ProtocolError(code: .internalError, message: "Couldn't list \(path): \(String(cString: strerror(code)))")
        }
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
