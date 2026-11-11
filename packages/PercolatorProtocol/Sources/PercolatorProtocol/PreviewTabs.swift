import Foundation

/// A file preview tab of a session: `Surface.preview(id)` shows it (ADR 0004). `path` is the daemon's stored form:
/// workspace-relative for a workspace file, else the absolute path with its folder canonicalized. Added in 88 (#475).
public struct PreviewTab: Codable, Hashable, Sendable, Identifiable {
    public var id: PreviewTabID
    public var path: String
    public init(id: PreviewTabID, path: String) { self.id = id; self.path = path }
}

/// `preview.open`'s params; answered `.previewTab`. `path` as `files.read` takes it; `region` nil = side. Added in 88 (#475).
public struct PreviewOpenParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var path: String
    public var region: LayoutRegion?
    public init(sessionID: SessionID, path: String, region: LayoutRegion? = nil) {
        self.sessionID = sessionID; self.path = path; self.region = region
    }
}

extension KeyedDecodingContainer {
    /// `Session.previewTabs`, tolerantly: entries with a bad id or a missing/empty path dropped, a repeated id keeps the
    /// first; nil when absent, not a list, or nothing is left.
    func decodeLossyPreviewTabs(forKey key: Key) -> [PreviewTab]? {
        guard let all = decodeLossyList(PreviewTab.self, forKey: key) else { return nil }
        var seen = Set<PreviewTabID>()
        let kept = all.filter { !$0.path.isEmpty && seen.insert($0.id).inserted }
        return kept.isEmpty ? nil : kept
    }
}
