import AppKit
import PercolatorProtocol

/// A browser tab's favicon (#398) as the tab bar draws it: the daemon's PNG decoded once per distinct bytes (tab bar
/// bodies re-run on every session change). Nil = not a valid favicon or not decodable: the tab bar keeps the globe.
@MainActor
enum TabFavicon {
    private final class Entry {
        let image: NSImage?
        init(_ image: NSImage?) { self.image = image }
    }

    private static let cache: NSCache<NSData, Entry> = {
        let cache = NSCache<NSData, Entry>()
        cache.countLimit = 64
        return cache
    }()

    static func image(_ png: Data) -> NSImage? {
        let key = png as NSData
        if let hit = cache.object(forKey: key) { return hit.image }
        let image = BrowserFavicon.isValid(png) ? NSImage(data: png).flatMap { $0.isValid && $0.size.width > 0 ? $0 : nil } : nil
        cache.setObject(Entry(image), forKey: key)
        return image
    }
}
