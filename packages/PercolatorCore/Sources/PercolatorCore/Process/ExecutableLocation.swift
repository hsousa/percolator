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
