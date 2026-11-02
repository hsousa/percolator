import Foundation
import PercolatorProtocol

/// `files.read`'s content rules over an already-confined URL: images by extension and magic bytes up to
/// `FileContent.maxImageBytes`, else UTF-8 text (first `maxTextBytes`), else binary. Opens `O_NOFOLLOW_ANY | O_NONBLOCK`
/// (no symlink in any component: `Confinement` can leave a dangling or swapped-in one) and checks with `fstat`, so a FIFO
/// swapped in never blocks.
enum FileReader {
    /// A NUL in this many leading bytes makes a file binary.
    static let sniffBytes = 8192

    enum ImageKind: Equatable {
        case png, jpeg, gif, webp, heic, svg, pdf

        init?(extension ext: String) {
            switch ext.lowercased() {
            case "png": self = .png
            case "jpg", "jpeg": self = .jpeg
            case "gif": self = .gif
            case "webp": self = .webp
            case "heic", "heif": self = .heic
            case "svg": self = .svg
            case "pdf": self = .pdf
            default: return nil
            }
        }

        var mimeType: String {
            switch self {
            case .png: "image/png"
            case .jpeg: "image/jpeg"
            case .gif: "image/gif"
            case .webp: "image/webp"
            case .heic: "image/heic"
            case .svg: "image/svg+xml"
            case .pdf: "application/pdf"
            }
        }

        func matches(_ data: Data) -> Bool {
            let bytes = [UInt8](data.prefix(16))
            func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
                bytes.count >= offset + prefix.count && Array(bytes[offset ..< offset + prefix.count]) == prefix
            }
            switch self {
            case .png: return starts([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            case .jpeg: return starts([0xFF, 0xD8, 0xFF])
            case .gif: return starts(Array("GIF87a".utf8)) || starts(Array("GIF89a".utf8))
            case .webp: return starts(Array("RIFF".utf8)) && starts(Array("WEBP".utf8), at: 8)
            case .heic:
                let brands = ["heic", "heix", "hevc", "hevx", "mif1", "msf1", "heim", "heis"]
                return starts(Array("ftyp".utf8), at: 4) && brands.contains { starts(Array($0.utf8), at: 8) }
            case .pdf: return starts(Array("%PDF-".utf8))
            case .svg: return String(decoding: data.prefix(1024), as: UTF8.self).lowercased().contains("<svg")
            }
        }
    }

    private enum Opened {
        case content(Data, size: Int64)
        case directory
        case notRegular(size: Int64)
        case failed(Int32)
    }

    static func content(at url: URL, path: String) throws -> FileContent {
        let image = ImageKind(extension: url.pathExtension)
        switch open(url, isImage: image != nil) {
        case .directory:
            throw ProtocolError(code: .invalidRequest, message: "\(path) is a folder")
        case .notRegular(let size):
            return .binary(size: size)
        case .failed(let code):
            throw error(errno: code, path: path)
        case let .content(data, size):
            if let image, image.matches(data) {
                return size <= Int64(FileContent.maxImageBytes) ? .image(data, type: image.mimeType, size: size) : .binary(size: size)
            }
            let head = data.prefix(FileContent.maxTextBytes)
            let truncated = data.count > FileContent.maxTextBytes
            guard !head.prefix(sniffBytes).contains(0), let text = utf8Text(Data(head), truncated: truncated) else {
                return .binary(size: size)
            }
            return .text(text, truncated: truncated, size: size)
        }
    }

    /// `data` as UTF-8; when `truncated`, a character the cut split (up to 3 trailing bytes) is dropped. Nil: not UTF-8.
    static func utf8Text(_ data: Data, truncated: Bool) -> String? {
        if let text = String(validating: data, as: UTF8.self) { return text }
        guard truncated else { return nil }
        for cut in 1 ... 3 where data.count > cut {
            if let text = String(validating: data.dropLast(cut), as: UTF8.self) { return text }
        }
        return nil
    }

    private static func open(_ url: URL, isImage: Bool) -> Opened {
        var descriptor: Int32
        repeat {
            descriptor = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        } while descriptor < 0 && errno == EINTR
        // ELOOP: a symlink in some component (a broken one `Confinement` couldn't resolve, or one swapped in since).
        // Never followed; reads as missing.
        guard descriptor >= 0 else { return .failed(errno == ELOOP ? ENOENT : errno) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { return .failed(errno) }
        switch info.st_mode & S_IFMT {
        case S_IFDIR: return .directory
        case S_IFREG: break
        default: return .notRegular(size: Int64(info.st_size))
        }
        // Text reads maxTextBytes + 1 (one past the cut decides `truncated`). An image reads whole up to the image limit; over it
        // only the text window (magic + text fallback), so an 8 MiB read is never spent on a `binary` answer.
        let fileSize = Int(info.st_size)
        let cap = isImage && fileSize <= FileContent.maxImageBytes ? FileContent.maxImageBytes : FileContent.maxTextBytes + 1
        let limit = min(fileSize, cap)
        var data = Data(count: limit)
        var total = 0
        while total < limit {
            let count = data.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress! + total, limit - total) }
            if count < 0 {
                if errno == EINTR { continue }
                return .failed(errno)
            }
            if count == 0 { break }
            total += count
        }
        data.count = total
        return .content(data, size: Int64(info.st_size))
    }

    private static func error(errno code: Int32, path: String) -> ProtocolError {
        switch code {
        case EACCES, EPERM: ProtocolError(code: .permissionDenied, message: "Percolator can't read \(path).")
        case ENOENT, ENOTDIR: ProtocolError(code: .notFound, message: "No such file: \(path)")
        default: ProtocolError(code: .internalError, message: "Couldn't read \(path): \(String(cString: strerror(code)))")
        }
    }
}
