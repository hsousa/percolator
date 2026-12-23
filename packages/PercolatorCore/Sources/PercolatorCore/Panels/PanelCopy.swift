import Darwin
import Foundation

/// THE copy of a panel folder into a panels folder (#1430; Customize is its first caller, #1476 adds more targets). The
/// copy is made beside its place under a hidden name (`PanelCatalog` lists none) and renamed into it whole, so a half copy
/// is never a panel. Symlinks are copied as links, never followed. Blocking: run it off the cooperative pool.
enum PanelCopy {
    enum Failure: Error, Equatable {
        /// `root` already has something of that name.
        case exists
        /// More than `PanelFolderHash.maxEntries` or `maxBytes`.
        case tooLarge
        /// Not a real folder, an entry that can't be read, or one that isn't a file, folder or link.
        case unreadable
        /// The source changed while it was copied.
        case changed
        case failed(String)
    }

    /// Copies the panel folder `source` to `root/name` (made when missing), returning it. `replacing`: whatever is there
    /// is swapped for the new copy in one step, never missing in between; otherwise it is `exists`. `mark`: written on the
    /// copy's folder (`mark(of:)`). A failure changes nothing at `root/name`.
    @discardableResult
    static func copy(_ source: URL, to root: URL, name: String, replacing: Bool = false, mark: String? = nil) throws(Failure) -> URL {
        let target = root.appending(path: name, directoryHint: .isDirectory)
        guard replacing || !entryExists(target) else { throw .exists }
        guard PanelCatalog.isRealDirectory(source), holdsOnlyCopyable(source) else { throw .unreadable }
        let hash = try hashed(source)
        let staged = root.appending(path: ".\(name).copy-\(UUID().uuidString.lowercased())", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staged) }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: staged)
        } catch {
            throw .failed(error.localizedDescription)
        }
        guard try hashed(staged) == hash else { throw .changed }
        if let mark, !setMark(mark, on: staged) { throw .failed(String(cString: strerror(errno))) }
        // Exclusive: something that came there meanwhile is never replaced. Swapped: `staged` is then what was there.
        let flag = replacing && entryExists(target) ? RENAME_SWAP : RENAME_EXCL
        guard renamex_np(staged.path, target.path, UInt32(flag)) == 0 else {
            throw errno == EEXIST ? .exists : .failed(String(cString: strerror(errno)))
        }
        return target
    }

    /// The id Customize put on a copy and on the bundled files it came from: an extended attribute of the folder, so it
    /// moves with it, changes none of its files and is no part of `PanelFolderHash`. Nil: none.
    static func mark(of folder: URL) -> String? {
        var bytes = [UInt8](repeating: 0, count: 128)
        let count = getxattr(folder.path, markName, &bytes, bytes.count, 0, XATTR_NOFOLLOW)
        return count > 0 ? String(bytes: bytes.prefix(count), encoding: .utf8) : nil
    }

    private static let markName = "com.butitworks.percolator.panel-copy"

    private static func setMark(_ mark: String, on folder: URL) -> Bool {
        let bytes = Array(mark.utf8)
        return setxattr(folder.path, markName, bytes, bytes.count, 0, XATTR_NOFOLLOW) == 0
    }

    static func entryExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func hashed(_ folder: URL) throws(Failure) -> String {
        do {
            return try PanelFolderHash.hash(of: folder)
        } catch {
            throw error == .tooLarge ? .tooLarge : .unreadable
        }
    }

    /// No FIFO, socket or device in it: copying one could block, and none belongs in a panel.
    private static func holdsOnlyCopyable(_ folder: URL) -> Bool {
        guard let entries = FileManager.default.enumerator(atPath: folder.path) else { return false }
        while entries.nextObject() != nil {
            switch entries.fileAttributes?[.type] as? FileAttributeType {
            case .typeRegular?, .typeDirectory?, .typeSymbolicLink?: continue
            default: return false
            }
        }
        return true
    }
}
