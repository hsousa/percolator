import Foundation

/// The one rule for an icon symbol name (`project.updateSetting` and config reads, #133): non-empty, at most `maxBytes`
/// UTF-8 bytes, no control characters. Whether the name is a real SF Symbol is the client's check.
enum IconSymbolRule {
    static let maxBytes = 128

    static func isValid(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= maxBytes && !name.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }
}

/// A project icon image that passed `ConfigLoader.checkedIconImage`.
struct CheckedIconImage {
    /// After symlinks, inside the repo root.
    var url: URL
    var size: Int
    var modified: Date?
}

/// Why an image isn't a valid icon; `reason` completes `"appearance.icon" image "<path>" …; ignored`.
struct IconImageRejection: Error {
    var reason: String
}

extension ConfigLoader {
    /// The one set of image rules (config read, icon search, request handlers): relative to `repositoryRoot`, resolving
    /// inside it after symlinks, a regular file with a png/jpg/jpeg/heic/pdf/svg extension of at most 1 MiB.
    static func checkedIconImage(_ path: String, repositoryRoot: URL) -> Result<CheckedIconImage, IconImageRejection> {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else {
            return .failure(IconImageRejection(reason: "must be relative to the repository root"))
        }
        let root = repositoryRoot.resolvingSymlinksInPath().standardizedFileURL
        let resolved = repositoryRoot.appending(path: path).resolvingSymlinksInPath().standardizedFileURL
        guard resolved.pathComponents.count > root.pathComponents.count, resolved.pathComponents.starts(with: root.pathComponents) else {
            return .failure(IconImageRejection(reason: "is outside the repository"))
        }
        guard iconImageExtensions.contains(resolved.pathExtension.lowercased()) else {
            return .failure(IconImageRejection(reason: "isn't a PNG, JPEG, HEIC, PDF or SVG"))
        }
        let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        guard values?.isRegularFile == true, let size = values?.fileSize else {
            return .failure(IconImageRejection(reason: "isn't a file"))
        }
        guard size <= maxIconImageBytes else { return .failure(IconImageRejection(reason: "is larger than 1 MiB")) }
        return .success(CheckedIconImage(url: resolved, size: size, modified: values?.contentModificationDate))
    }
}
