import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the host gives the composer for attachments (#130); nil input = no attachment affordances (previews, tests).
@MainActor public struct ComposerAttachmentsInput {
    /// The window's draft for the agent (attachments, kept press, sends), kept by the host so it outlives the composer.
    public let draft: ComposerDraft
    /// Stored attachments' bytes for thumbnails; nil: icons only (and local originals).
    public let previews: AttachmentPreviews?
    /// A file Quick Look can show for a placed item (`UploadSource` = its local original while the draft knows it); nil:
    /// no preview.
    public let previewFile: @MainActor (ComposerAttachments.Item, UploadSource?) async -> URL?
    /// UI-test seam: Add Files… attaches this file without the open panel.
    public let testAttachFile: URL?
    /// A file Quick Look can show for a sent or queued prompt's stored attachment (the transcript row's click); nil: none.
    public let transcriptPreviewFile: (@MainActor (AttachmentInfo) async -> URL?)?

    public init(
        draft: ComposerDraft, previews: AttachmentPreviews?,
        previewFile: @escaping @MainActor (ComposerAttachments.Item, UploadSource?) async -> URL?, testAttachFile: URL? = nil,
        transcriptPreviewFile: (@MainActor (AttachmentInfo) async -> URL?)? = nil
    ) {
        self.draft = draft
        self.previews = previews
        self.previewFile = previewFile
        self.testAttachFile = testAttachFile
        self.transcriptPreviewFile = transcriptPreviewFile
    }
}
