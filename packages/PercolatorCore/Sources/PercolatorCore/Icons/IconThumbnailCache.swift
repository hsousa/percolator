import CryptoKit
import Foundation
import ImageIO
import os
import PercolatorProtocol

/// Daemon-rendered icon thumbnails for `project.iconImage(pixels:)` (#133), kept in daemon state
/// (`<home>/icon-cache/<project folder>/<sha256(source)>-<sha256(token)>-<side>.png`, never in the repo). The token
/// (path + mtime + size) is in the name, so a changed source misses and renders anew; writing an entry evicts that
/// source's entries of other tokens; the whole folder is disposable (an unreadable or undecodable entry is rendered again,
/// a failed write still answers). Filesystem only, no state of its own: any number of copies share the folder.
struct IconThumbnailCache: Sendable {
    /// The sizes served; a request is clamped up to the nearest (past the largest = the largest).
    static let sides = [64, 128, 256]
    /// Per project folder at most this many entries; the oldest go first (candidates that left the repo linger otherwise).
    static let maxEntries = 128
    private static let hashCharacters = 32
    /// Sources every client decodes; any other type is only useful rendered.
    private static let bitmapTypes: Set<String> = ["png", "jpg", "jpeg", "heic"]
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "icons")

    let root: URL
    /// `(original bytes, type, side) -> PNG`; injected by tests to count renders.
    let render: @Sendable (Data, String, Int) -> Data?

    init(root: URL, render: @escaping @Sendable (Data, String, Int) -> Data? = IconThumbnailRenderer.png(from:type:side:)) {
        self.root = root
        self.render = render
    }

    /// The side served for a requested `pixels`: nil (the original) for nil or not positive.
    static func side(for pixels: Int?) -> Int? {
        guard let pixels, pixels > 0 else { return nil }
        return sides.first { $0 >= pixels } ?? sides.last
    }

    /// `image` (of the repo-relative `source`) as a PNG thumbnail of the side `pixels` clamps to, `token` unchanged.
    /// The original as is for nil pixels, a failed render, or a bitmap smaller than its thumbnail (a vector source's PNG
    /// is answered whatever its size: iOS decodes no SVG).
    func thumbnail(of image: ProjectIconImage, source: String, project: ProjectID, pixels: Int?) -> ProjectIconImage {
        guard let side = Self.side(for: pixels) else { return image }
        let directory = directory(for: project)
        let name = Self.entryName(source: source, token: image.token, side: side)
        let png: Data
        if let cached = Self.readEntry(directory.appending(path: name), side: side) {
            png = cached
        } else {
            guard let rendered = render(image.data, image.type, side) else { return image }
            png = rendered
            store(rendered, named: name, source: source, in: directory)
        }
        if png.count > image.data.count, Self.bitmapTypes.contains(image.type) { return image }
        return ProjectIconImage(data: png, type: "png", token: image.token)
    }

    /// Deletes the project's folder (project removal). Failures logged.
    func removeProject(_ id: ProjectID) {
        let directory = directory(for: id)
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            Self.logger.warning("Couldn't remove the icon cache \(directory.path, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    func directory(for id: ProjectID) -> URL {
        root.appending(path: Self.folderName(id), directoryHint: .isDirectory)
    }

    /// The project id (`host:local`) as one safe path component: bytes outside `[A-Za-z0-9_-]` as `%XX` (so never `.`,
    /// `..` or `/`), distinct ids distinct names; a long one hashed.
    static func folderName(_ id: ProjectID) -> String {
        var name = ""
        for byte in id.description.utf8 {
            let safe = (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) || byte == 0x2D || byte == 0x5F
            name += safe ? String(UnicodeScalar(byte)) : String(format: "%%%02X", byte)
        }
        guard !name.isEmpty, name.utf8.count <= 128 else { return "id-" + hash(id.description) }
        return name
    }

    static func entryName(source: String, token: String, side: Int) -> String {
        "\(sourcePrefix(source))\(hash(token))-\(side).png"
    }

    private static func sourcePrefix(_ source: String) -> String { hash(source) + "-" }

    private static func hash(_ text: String) -> String {
        String(SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined().prefix(hashCharacters))
    }

    /// The entry's PNG when it is a regular file that decodes completely within `side`; nil otherwise (render again).
    private static func readEntry(_ url: URL, side: Int) -> Data? {
        guard let data = IconImageStore.readRegularFile(url, max: ConfigLoader.maxIconImageBytes),
              data.starts(with: [0x89, 0x50, 0x4E, 0x47]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width <= side, image.height <= side else { return nil }
        return data
    }

    /// Writes the entry atomically (temp + rename), then removes the source's entries of other tokens and, past
    /// `maxEntries`, the oldest. Failures logged: the thumbnail is answered anyway.
    private func store(_ png: Data, named name: String, source: String, in directory: URL) {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try png.write(to: directory.appending(path: name), options: .atomic)
        } catch {
            Self.logger.warning("Couldn't cache an icon thumbnail in \(directory.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return
        }
        let prefix = Self.sourcePrefix(source)
        let token = String(name.dropFirst(prefix.count).prefix(Self.hashCharacters))
        guard var names = try? manager.contentsOfDirectory(atPath: directory.path) else { return }
        for other in names where other.hasPrefix(prefix) && !other.dropFirst(prefix.count).hasPrefix(token) {
            try? manager.removeItem(at: directory.appending(path: other))
        }
        names = (try? manager.contentsOfDirectory(atPath: directory.path)) ?? []
        guard names.count > Self.maxEntries else { return }
        let dated = names.map { other -> (String, Date) in
            let attributes = try? manager.attributesOfItem(atPath: directory.appending(path: other).path)
            return (other, attributes?[.modificationDate] as? Date ?? .distantPast)
        }
        for (other, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(names.count - Self.maxEntries) where other != name {
            try? manager.removeItem(at: directory.appending(path: other))
        }
    }
}
