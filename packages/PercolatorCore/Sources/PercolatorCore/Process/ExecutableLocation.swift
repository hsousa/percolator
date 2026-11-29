import Darwin
import Foundation

/// Where the running executable lives (`_NSGetExecutablePath`, symlinks resolved): `Contents/Helpers` for the app's
/// embedded `percolatord`. Not `Bundle.main`, which inside an app's `Contents/Helpers` may be the app.
public enum ExecutableLocation {
    public static func directory() -> URL? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        let path = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
    }
}

/// Finds an executable shipped next to `percolatord` (`PTYSpawnHelper`, `XcslotHelper`, `McpServerSetup`): next to the running executable,
/// then next to the image holding this code, or, when that image is inside an `.xctest` bundle (package tests), next to
/// the bundle.
enum BundledExecutable {
    static func locate(_ name: String, in directories: [URL] = candidateDirectories()) -> URL? {
        directories.lazy.map { $0.appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// - Parameter besideTestBundle: false leaves the `.xctest`'s folder out.
    static func candidateDirectories(besideTestBundle: Bool = true) -> [URL] {
        var directories: [URL] = []
        if let executable = ExecutableLocation.directory() { directories.append(executable) }
        var info = Dl_info()
        if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
            let image = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
            directories.append(image.deletingLastPathComponent())
            if besideTestBundle, let bundle = sequence(first: image, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() }).first(where: { $0.pathExtension == "xctest" }) {
                directories.append(bundle.deletingLastPathComponent())
            }
        }
        return directories
    }
}
