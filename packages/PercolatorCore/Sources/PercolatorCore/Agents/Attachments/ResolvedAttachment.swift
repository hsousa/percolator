import Foundation
import PercolatorProtocol

/// An image made ready for a provider before the turn is written (`AgentProvider.prepareAttachments`).
enum PreparedImage: Hashable, Sendable {
    /// Bytes to embed (Claude).
    case inline(mediaType: String, data: Data)
    /// A file the provider reads itself (Codex): the stored file, or its converted PNG sibling.
    case file(URL)
    /// Couldn't be prepared: the provider names its path in the text instead.
    case unavailable
}

/// A prompt's attachment as a turn sends it: its token number, what the store holds, and the stored file's absolute path.
struct ResolvedAttachment: Hashable, Sendable {
    var number: Int
    var info: AttachmentInfo
    var path: URL
    /// Set by the provider's preparation for images; nil before it runs (and for files).
    var image: PreparedImage?
}
