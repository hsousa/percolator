import Foundation
import os
import PercolatorProtocol

/// Reads a project's resolved icon image and imports a new one (`project.iconImage`, `project.importIcon`, #133).
/// Every check goes through `ConfigLoader.checkedIconImage` or the same extension/size limits.
struct IconImageStore {
    /// The directory (inside the repo root) holding an imported icon.
    static let directoryName = ".percolator"
    static let baseName = "icon"
    /// The infix of a personal import written beside a protected (tracked or Shared) icon: `icon.local.<ext>`.
    static let localInfix = "local"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "icons")

    /// The bytes of `resolved`'s image (a detected icon may be an Icon Composer bundle, #902), re-validated now; the token is recomputed from disk (it may differ from
    /// `resolved`'s: the file changed since). `notFound` for a symbol, or an image that no longer passes the rules.
    /// The checked file is opened `O_NOFOLLOW_ANY | O_NONBLOCK` and judged by `fstat` on that descriptor (a regular file
    /// of at most 1 MiB), reading at most its size + 1 bytes, so a file swapped (symlink, FIFO, bigger file) after the check
    /// is never followed, blocked on, or read whole.
    func read(root: URL, resolved: ResolvedProjectIcon) throws -> ProjectIconImage {
        guard case .image(let path, _) = resolved else {
            throw ProtocolError(code: .notFound, message: "The project has no readable icon image")
        }
        return try read(root: root, path: path)
    }

    /// The bytes of the repo-relative `path` (a search candidate): an image under the same rules and reads as the
    /// resolved icon, or an Icon Composer bundle (`*.icon`) rendered to PNG (`IconComposerRenderer`). `notFound` otherwise.
    func read(root: URL, path: String) throws -> ProjectIconImage {
        if IconComposerRenderer.isBundlePath(path) {
            guard case .success(let rendered) = IconComposerRenderer().render(path, repositoryRoot: root) else {
                throw ProtocolError(code: .notFound, message: "\(path) isn't a renderable Icon Composer bundle")
            }
            return ProjectIconImage(data: rendered.png, type: "png", token: rendered.token)
        }
        guard case .success(let file) = ConfigLoader.checkedIconImage(path, repositoryRoot: root),
              // Canonical (realpath): Foundation's symlink resolution leaves `/var` for `/private/var`, a link.
              let data = Self.readRegularFile(file.url.canonicalized, max: ConfigLoader.maxIconImageBytes),
              case .image(_, let token)? = IconResolver.image(path, root: root) else {
            throw ProtocolError(code: .notFound, message: "The project has no readable icon image at \(path)")
        }
        let ext = file.url.pathExtension.lowercased()
        return ProjectIconImage(data: data, type: ext == "jpg" ? "jpeg" : ext, token: token)
    }

    /// At most `max` bytes of the regular file at `url` (no symbolic link in any component); nil otherwise or when larger.
    static func readRegularFile(_ url: URL, max: Int) -> Data? {
        var descriptor: Int32
        repeat {
            descriptor = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return readRegular(descriptor: descriptor, max: max)
    }

    /// At most `max` bytes of the open `descriptor` when `fstat` says it's a regular file of at most `max` bytes (read
    /// up to its size + 1, so a file grown since is refused); nil otherwise. The caller closes it.
    static func readRegular(descriptor: Int32, max: Int) -> Data? {
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= max else { return nil }
        // Sized by `fstat`; one byte more tells a file that grew since apart (refused).
        let size = Int(info.st_size)
        let limit = size + 1
        var data = Data(count: limit)
        var total = 0
        while total < limit {
            let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + total, limit - total) }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { break }
            total += count
        }
        guard total <= size else { return nil }
        data.count = total
        return data
    }

    /// `icon.<ext>` or `icon.local.<ext>` (one extension, no other dots): a name an import may write or replace.
    static func isIconName(_ name: String) -> Bool {
        let prefix = baseName + "."
        guard name.hasPrefix(prefix) else { return false }
        var rest = Substring(name.dropFirst(prefix.count))
        if rest.hasPrefix(localInfix + ".") { rest = rest.dropFirst(localInfix.count + 1) }
        return !rest.isEmpty && !rest.contains(".")
    }

    /// Stores `data` in `<root>/.percolator/` and answers its repo-relative path: `icon.<ext>`, or `icon.local.<ext>` when
    /// any icon name is in `keeping` (git-tracked, or named by the Shared layer). Afterwards removes the other icon
    /// files not in `keeping` (a failure there is logged: the icon was written). `invalidRequest` for an unsupported or
    /// mismatched type, more than 1 MiB, a protected target, or a symbolic link in the way. Everything below the root
    /// goes through a descriptor of `.percolator` opened `O_NOFOLLOW | O_DIRECTORY` (`openat`/`renameat`/`unlinkat`), so
    /// a symbolic link swapped in after a check is never written through.
    func importImage(root: URL, data: Data, ext rawExt: String, keeping: Set<String> = []) throws -> String {
        let ext = rawExt.lowercased()
        guard ConfigLoader.iconImageExtensions.contains(ext) else {
            throw Self.invalid("An icon is a PNG, JPEG, HEIC, PDF or SVG")
        }
        guard data.count <= ConfigLoader.maxIconImageBytes else { throw Self.invalid("An icon image is at most 1 MiB") }
        guard Self.magicMatches(data, ext: ext) else { throw Self.invalid("The file isn't a valid \(ext.uppercased()) image") }

        let protected = keeping.filter(Self.isIconName)
        let name = protected.isEmpty ? "\(Self.baseName).\(ext)" : "\(Self.baseName).\(Self.localInfix).\(ext)"
        guard !protected.contains(name) else {
            throw Self.invalid("\(Self.directoryName)/\(name) is tracked by git or shared; Percolator won't replace it")
        }
        let directory = try Self.openDirectory(root: root)
        defer { close(directory) }
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_mode & S_IFMT == S_IFLNK {
            throw Self.invalid("\(Self.directoryName)/\(name) is a symbolic link; Percolator won't write through it")
        }
        try Self.write(data, named: name, in: directory)
        for other in Self.names(in: directory) where other != name && Self.isIconName(other) && !keeping.contains(other) {
            if unlinkat(directory, other, 0) != 0 {
                let code = errno
                Self.logger.warning("Couldn't remove the older icon \(Self.directoryName, privacy: .public)/\(other, privacy: .public): errno \(code)")
            }
        }
        return "\(Self.directoryName)/\(name)"
    }

    /// Renders the repo-relative Icon Composer bundle `sourcePath` and stores the PNG like `importImage` (same names,
    /// protections and cleanup). `invalidRequest` when it isn't a `*.icon` bundle inside the repo that renders.
    func importBundle(root: URL, sourcePath: String, keeping: Set<String> = []) throws -> String {
        guard IconComposerRenderer.isBundlePath(sourcePath) else { throw Self.invalid("Only an Icon Composer bundle (.icon) can be imported from the project") }
        switch IconComposerRenderer().render(sourcePath, repositoryRoot: root) {
        case .success(let rendered):
            return try importImage(root: root, data: rendered.png, ext: "png", keeping: keeping)
        case .failure(let rejection):
            throw Self.invalid("\(sourcePath) \(rejection.reason)")
        }
    }

    /// `.percolator` under `root` (created when missing), opened without following a symbolic link.
    private static func openDirectory(root: URL) throws -> Int32 {
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard rootFD >= 0 else { throw internalError("Couldn't open the project folder", errno) }
        defer { close(rootFD) }
        if mkdirat(rootFD, directoryName, 0o755) != 0, errno != EEXIST {
            throw internalError("Couldn't create \(directoryName)", errno)
        }
        let directory = openat(rootFD, directoryName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            let code = errno
            if code == ELOOP || code == ENOTDIR {
                throw invalid("\(directoryName) isn't a plain folder; Percolator won't write through it")
            }
            throw internalError("Couldn't open \(directoryName)", code)
        }
        return directory
    }

    /// Writes a temp file beside `name` (`O_CREAT | O_EXCL | O_NOFOLLOW`) and renames it over `name`.
    private static func write(_ data: Data, named name: String, in directory: Int32) throws {
        let temp = ".\(name).\(UUID().uuidString).tmp"
        let fd = openat(directory, temp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw internalError("Couldn't store the icon", errno) }
        var failure: Int32?
        data.withUnsafeBytes { buffer in
            var written = 0
            while written < buffer.count {
                let count = Darwin.write(fd, buffer.baseAddress! + written, buffer.count - written)
                if count < 0 {
                    if errno == EINTR { continue }
                    failure = errno
                    return
                }
                written += count
            }
        }
        if close(fd) != 0, failure == nil { failure = errno }
        if failure == nil, renameat(directory, temp, directory, name) != 0 { failure = errno }
        if let failure {
            unlinkat(directory, temp, 0)
            throw internalError("Couldn't store the icon", failure)
        }
    }

    /// The entry names of the open directory (a duplicate descriptor, so `directory` stays open).
    private static func names(in directory: Int32) -> [String] {
        let fd = dup(directory)
        guard fd >= 0 else { return [] }
        guard let dir = fdopendir(fd) else {
            close(fd)
            return []
        }
        defer { closedir(dir) }
        rewinddir(dir)
        var names: [String] = []
        while let item = readdir(dir) {
            let length = Int(item.pointee.d_namlen)
            let name = withUnsafeBytes(of: item.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if name != ".", name != ".." { names.append(name) }
        }
        return names
    }

    /// The names in `.percolator/` an import must keep in `root`: icon files git tracks (`ls-files`; git project only),
    /// and the file the Shared layer's icon names. A git failure keeps every existing icon file (never delete blindly).
    static func protectedNames(root: URL, isGitRepository: Bool, shared: ProjectSettingValue?, git: Git = Git()) async -> Set<String> {
        var names: Set<String> = []
        let prefix = directoryName + "/"
        if case .icon(.image(let path))? = shared, path.hasPrefix(prefix) {
            names.insert(String(path.dropFirst(prefix.count)))
        }
        guard isGitRepository else { return names }
        do {
            let listed = try await git.run(DiffComputer.readOnly + ["ls-files", "-z", "--", directoryName], in: root)
            for path in listed.split(separator: "\0") where path.hasPrefix(prefix) {
                names.insert(String(path.dropFirst(prefix.count)))
            }
        } catch {
            logger.warning("Couldn't list tracked icons in \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            let existing = (try? FileManager.default.contentsOfDirectory(atPath: root.appending(path: directoryName).path)) ?? []
            names.formUnion(existing.filter(isIconName))
        }
        return names
    }

    private static func invalid(_ message: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: message) }

    private static func internalError(_ message: String, _ code: Int32) -> ProtocolError {
        ProtocolError(code: .internalError, message: "\(message): \(String(cString: strerror(code)))")
    }

    static func magicMatches(_ data: Data, ext: String) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        switch ext {
        case "png": return bytes.starts(with: [0x89, 0x50, 0x4E, 0x47])
        case "jpg", "jpeg": return bytes.starts(with: [0xFF, 0xD8, 0xFF])
        case "pdf": return bytes.starts(with: Array("%PDF".utf8))
        case "heic":
            guard bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) else { return false }
            return ["heic", "heix", "mif1"].contains(String(decoding: bytes[8..<12], as: UTF8.self))
        case "svg":
            return String(data: data, encoding: .utf8)?.contains("<svg") == true
        default: return false
        }
    }
}
