import Foundation
import PercolatorProtocol

/// Where a cloned or new project goes (#1725): THE rule for `host.checkDestination`, and for what creates the folder once
/// the person confirms (`claim`, which checks again). Unconfined, like `HostBrowser`.
struct ProjectDestination: Sendable {
    /// The host's home (a temp folder in tests).
    let home: URL
    /// `FolderRisks.syncedHomeFolders()`; none in tests that don't ask.
    var syncedHomeFolders: Set<String> = []
    /// Makes one folder: 0 or `errno` (tests get between the check and the claim here).
    var makeFolder: @Sendable (String) -> Int32 = { mkdir($0, 0o777) == 0 ? 0 : errno }

    /// The folders a claim made, outermost first, for a clone or creation that fails afterwards.
    struct Claim: Sendable {
        /// The project's folder: it exists and was empty.
        let url: URL
        fileprivate(set) var created: [URL] = []

        /// Removes the folders the claim made that are empty, and never anything in them: what was put in `url` since is
        /// its maker's to remove first. One that is gone already doesn't keep the ones above it.
        func release() {
            for folder in created.reversed() where rmdir(folder.path) != 0 && errno != ENOENT { return }
        }
    }

    /// Whether a project can go at `name` in `parent`; creates nothing. Nil `name`: only whether `parent` takes a folder.
    /// A folder macOS guards is looked into only when it is in `opened` (`unchecked` otherwise): the prompt would show on a
    /// screen nobody may be at, for a folder that is only highlighted or half typed.
    /// Throws for a path that isn't absolute (`invalidRequest`) or that can't be looked up (`permissionDenied`).
    func check(parent: String, name: String?, opened: String?) throws -> HostDestination {
        let asked = URL(fileURLWithPath: try HostBrowser.absolute(parent, home: home), isDirectory: true)
        let risks = FolderRisks(home: home, syncedHomeFolders: syncedHomeFolders)
        if try isGuarded(asked.path, opened: opened) {
            let valid = name.map(Self.isValidName) ?? true
            return HostDestination(
                path: valid ? name.map { asked.appending(path: $0).path } ?? asked.path : asked.path, parent: asked.path, home: home.canonicalized.path,
                state: valid ? .unchecked : .invalidName, risk: valid ? risks.risk(ofProjectIn: asked.path) : nil)
        }
        let found = try locate(parent)
        func answer(_ state: HostDestination.State, at url: URL? = nil) -> HostDestination {
            var answer = HostDestination(
                path: (url ?? found.parent).path, parent: found.parent.path, home: home.canonicalized.path, state: state,
                createsParent: !found.missing.isEmpty && (state == .newFolder))
            if answer.isAvailable { answer.risk = url.map { risks.risk(of: $0.path) } ?? risks.risk(ofProjectIn: found.parent.path) }
            return answer
        }
        guard found.isFolder else { return answer(.notAFolder) }
        let takesFolders = access(found.existing.path, W_OK | X_OK) == 0
        guard let name else { return answer(takesFolders ? .newFolder : .notWritable) }
        guard Self.isValidName(name) else { return answer(.invalidName) }
        let url = found.parent.appending(path: name, directoryHint: .isDirectory)
        guard found.missing.isEmpty, try Self.exists(url.path) else { return answer(takesFolders ? .newFolder : .notWritable, at: url) }
        guard Self.isFolder(url.path) else { return answer(.notAFolder, at: url) }
        let folder = url.canonicalized
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return answer(.notWritable, at: folder) }
        guard entries.isEmpty else { return answer(.notEmpty, at: folder) }
        return answer(access(folder.path, W_OK | X_OK) == 0 ? .emptyFolder : .notWritable, at: folder)
    }

    /// Checks again and makes the project's folder, with the parents it lacks. Refused (`invalidRequest`) with the reason
    /// when it was taken since; a failure part-way leaves nothing behind.
    func claim(parent: String, name: String) throws -> Claim {
        let destination = try check(parent: parent, name: name, opened: parent)
        guard destination.isAvailable else { throw Self.refusal(destination) }
        var claim = Claim(url: URL(fileURLWithPath: destination.path, isDirectory: true))
        guard destination.state == .newFolder else { return claim }
        var folders = [claim.url]
        while let outer = folders.last?.deletingLastPathComponent(), !Self.isFolder(outer.path), outer.path != "/" { folders.append(outer) }
        for folder in folders.reversed() {
            let code = makeFolder(folder.path)
            if code == 0 {
                claim.created.append(folder)
                continue
            }
            // A parent someone else just made will do; the project's own folder has to be ours.
            if code == EEXIST, folder != claim.url, Self.isFolder(folder.path) { continue }
            claim.release()
            if code == EEXIST { throw Self.refusal(try check(parent: parent, name: name, opened: parent)) }
            throw DirectoryLister.protocolError(errno: code, path: folder.path)
        }
        return claim
    }

    /// One folder name: no separator, `.`, `..` or control character, and short enough for the file system.
    static func isValidName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && name.utf8.count <= Int(NAME_MAX)
            && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
            && !name.allSatisfy(\.isWhitespace)
    }

    private static func refusal(_ destination: HostDestination) -> ProtocolError {
        let path = destination.path
        let message = switch destination.state {
        case .notEmpty, .newFolder, .emptyFolder: "\(path) already exists and isn't empty"
        case .notAFolder: "\(path) isn't a folder"
        case .notWritable: "Percolator can't write to \(path)"
        case .invalidName, .unchecked, .unknown: "That name can't be used for a folder"
        }
        return ProtocolError(code: .invalidRequest, message: message)
    }

    /// macOS may prompt for a look inside `path`, and the person hasn't opened it or a folder around it.
    private func isGuarded(_ path: String, opened: String?) throws -> Bool {
        guard HostBrowser.isPrivacyProtected(path, home: home.path) || HostBrowser.isPrivacyProtected(path, home: home.canonicalized.path)
        else { return false }
        guard let opened else { return true }
        func components(_ path: String) -> [String] { URL(fileURLWithPath: path).standardized.pathComponents.map { $0.lowercased() } }
        // Home being open says nothing about the guarded folders in it.
        let around = try HostBrowser.absolute(opened, home: home)
        guard HostBrowser.isPrivacyProtected(around, home: home.path) || HostBrowser.isPrivacyProtected(around, home: home.canonicalized.path)
        else { return true }
        return !components(path).starts(with: components(around))
    }

    private struct Located {
        /// The nearest folder (or file, `isFolder` false) that exists.
        var existing: URL
        /// The path components of the parent that don't exist yet.
        var missing: [String]
        var isFolder: Bool
        var parent: URL { missing.reduce(existing) { $0.appending(path: $1, directoryHint: .isDirectory) } }
    }

    private func locate(_ path: String) throws -> Located {
        var components = try HostBrowser.absolute(path, home: home).split(separator: "/").map(String.init).filter { $0 != "." }
        var missing: [String] = []
        while true {
            let current = "/" + components.joined(separator: "/")
            if try Self.exists(current) {
                let url = URL(fileURLWithPath: current, isDirectory: true)
                return Located(existing: url.canonicalized, missing: missing, isFolder: Self.isFolder(current))
            }
            guard let last = components.popLast() else { throw ProtocolError(code: .notFound, message: "No such folder: \(path)") }
            // Never folded: after a link `..` is another folder than the text says.
            guard last != ".." else { throw ProtocolError(code: .invalidRequest, message: "Not a folder that can be created: \(path)") }
            missing.insert(last, at: 0)
        }
    }

    /// Whether something (a dangling link too) is at `path`. Throws when that can't be told.
    private static func exists(_ path: String) throws -> Bool {
        var info = stat()
        if lstat(path, &info) == 0 { return true }
        switch errno {
        case ENOENT, ENOTDIR: return false
        case EACCES, EPERM: throw ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        default: throw ProtocolError(code: .invalidRequest, message: "Not a path that can be used: \(path)")
        }
    }

    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }
}
