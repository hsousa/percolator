#if os(macOS)
import CoreGraphics
import PercolatorClient
import PercolatorProtocol

/// The decoder each remote tab's media session feeds (#317), and the pixel budget its attach asks for. The registry's
/// `make` takes both when it builds the session (the first view of the tab), so the budget is fixed for the session's
/// life (v1: a resize never re-attaches; the daemon scales the page video into it).
@MainActor
public final class BrowserMediaDecoders {
    /// Budget when nothing better is known: 1920 x 1080.
    public nonisolated static let defaultMaxPixels = 1920 * 1080

    public init() {}

    private var decoders: [BrowserTabKey: LaneDecoder] = [:]
    private var budgets: [BrowserTabKey: Int] = [:]

    /// Pixels of a view of `size` points at `scale`, clamped to `BrowserMediaAttachParams.maxPixelsRange`; an empty or
    /// non-finite size (not laid out yet) -> `defaultMaxPixels`.
    public nonisolated static func maxPixels(size: CGSize, scale: CGFloat) -> Int {
        let range = BrowserMediaAttachParams.maxPixelsRange
        let s = scale.isFinite && scale > 0 ? scale : 1
        let pixels = Double(size.width * s) * Double(size.height * s)
        guard pixels.isFinite, pixels > 0 else { return min(max(defaultMaxPixels, range.lowerBound), range.upperBound) }
        return Int(min(max(pixels, Double(range.lowerBound)), Double(range.upperBound)))
    }

    /// Set before acquiring the key's session (only the first view's counts).
    public func setBudget(_ pixels: Int, for key: BrowserTabKey) { budgets[key] = pixels }

    /// The registry's: a fresh decoder for a new session of `key` (replaces an old one's).
    public func make(_ key: BrowserTabKey) -> LaneDecoder {
        let decoder = LaneDecoder()
        decoders[key] = decoder
        return decoder
    }

    /// The registry's: the budget for a new session of `key` (taken).
    public func takeBudget(_ key: BrowserTabKey) -> Int { budgets.removeValue(forKey: key) ?? Self.defaultMaxPixels }

    public func decoder(for key: BrowserTabKey) -> LaneDecoder? { decoders[key] }

    /// After a release left the key without a session.
    public func forget(_ key: BrowserTabKey) {
        decoders[key] = nil
        budgets[key] = nil
    }
}

extension RefCountedSessions where Key == BrowserTabKey, Session == BrowserMediaSession {
    /// Remote media views: each session's decoder and budget from `decoders`.
    @MainActor
    public convenience init(store: DaemonStore, decoders: BrowserMediaDecoders) {
        self.init { key in
            BrowserMediaSession(key: key, topic: SessionTopic(store, session: key.session), source: { store.browserMediaSource },
                                sink: decoders.make(key), maxPixels: decoders.takeBudget(key))
        }
    }
}
#endif
