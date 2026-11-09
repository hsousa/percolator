import Foundation
import ImageIO
import os

/// Rendered device frame PNGs (#351), kept in daemon state (`PercolatorPaths.deviceChromeCacheRoot`), named by
/// `DeviceChromeProvider.cacheName` (chrome id, screen, size and a fingerprint of the chrome's inputs, so a changed
/// chrome or screen misses). Disposable: an unreadable, non-PNG or undecodable entry is rendered again; a failed write is
/// logged and the frame still served. A write prunes the entries it supersedes: same `<chrome>-<screen>-<w>x<h>-` and
/// scale, another fingerprint (an older Xcode's or drawing's render). Filesystem only, no state of its own.
struct DeviceChromeCache: Sendable {
    /// Larger entries are ignored (re-rendered): a real 2x frame is well under 1 MiB.
    static let maxEntryBytes = 32 << 20
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "simulators")

    let root: URL

    /// The entry's PNG when it is a regular file with the PNG signature that decodes completely; nil otherwise.
    func read(_ name: String) -> Data? {
        let url = root.appending(path: name)
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, size <= Self.maxEntryBytes,
              let data = try? Data(contentsOf: url), Self.isPNG(data) else { return nil }
        return data
    }

    /// Writes the entry atomically (temp + rename), then removes its superseded siblings (`superseded`); failures logged.
    func write(_ png: Data, name: String) {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try png.write(to: root.appending(path: name), options: .atomic)
        } catch {
            Self.logger.warning("Couldn't cache a device frame in \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return
        }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for stale in Self.superseded(by: name, among: entries) {
            try? FileManager.default.removeItem(at: root.appending(path: stale))
        }
    }

    /// `<prefix>-<16 hex>-<scale>x.png` → (prefix with its trailing `-`, fingerprint, `<scale>x.png`); nil otherwise.
    private static func parts(_ name: String) -> (prefix: Substring, fingerprint: Substring, tail: Substring)? {
        guard let tailDash = name.lastIndex(of: "-") else { return nil }
        let tail = name[name.index(after: tailDash)...]
        let head = name[..<tailDash]
        guard tail.hasSuffix("x.png"), tail.dropLast(5).allSatisfy({ $0.isASCII && $0.isNumber }), tail.count > 5,
              let printDash = head.lastIndex(of: "-") else { return nil }
        let fingerprint = head[head.index(after: printDash)...]
        guard fingerprint.count == 16, fingerprint.allSatisfy(\.isHexDigit) else { return nil }
        return (name[...printDash], fingerprint, tail)
    }

    /// Entries `name` replaces: same prefix and scale, another fingerprint. Anything not shaped like a cache name is kept.
    static func superseded(by name: String, among entries: [String]) -> [String] {
        guard let new = parts(name) else { return [] }
        return entries.filter { entry in
            guard entry != name, let old = parts(entry) else { return false }
            return old.prefix == new.prefix && old.tail == new.tail && old.fingerprint != new.fingerprint
        }
    }

    /// PNG signature and a complete ImageIO decode of the first image.
    static func isPNG(_ data: Data) -> Bool {
        guard data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else { return false }
        return true
    }
}
