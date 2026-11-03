import PercolatorClient
import PercolatorProtocol
import QuickLook
import SwiftUI

/// What transcript rows need to show attachment thumbnails: the agent (reads are per agent), the host's bytes cache and
/// the Quick Look file for a stored attachment (nil: no preview on click). Identity-compared by the transcript table like
/// `LinkPreviewer`, so a host keeps one per agent surface.
@MainActor public final class TranscriptAttachments {
    public let agent: AgentID
    public let previews: AttachmentPreviews
    public let previewFile: (@MainActor (AttachmentInfo) async -> URL?)?
    public init(agent: AgentID, previews: AttachmentPreviews, previewFile: (@MainActor (AttachmentInfo) async -> URL?)? = nil) {
        self.agent = agent
        self.previews = previews
        self.previewFile = previewFile
    }
}

/// Keeps one `TranscriptAttachments` per (agent, previews): the transcript table compares it by identity, so a surface
/// must hand it the same instance on every body pass (and never a first frame without it).
///
/// `resolve` runs from a view body and mutates this plain (unobserved) class: it only caches, never invalidates a view.
/// The key is the agent and the previews' identity, not `previewFile` (closures can't be compared): the host's file closure
/// must stay valid for as long as those two do (it captures the same agent and previews), else build a new previews.
@MainActor final class TranscriptAttachmentsHolder {
    private var current: TranscriptAttachments?

    func resolve(agent: AgentID, input: ComposerAttachmentsInput?) -> TranscriptAttachments? {
        guard let previews = input?.previews else {
            current = nil
            return nil
        }
        if let current, current.agent == agent, current.previews === previews { return current }
        let made = TranscriptAttachments(agent: agent, previews: previews, previewFile: input?.transcriptPreviewFile)
        current = made
        return made
    }
}

private struct TranscriptAttachmentsKey: EnvironmentKey { static let defaultValue: TranscriptAttachments? = nil }

extension EnvironmentValues {
    public var transcriptAttachments: TranscriptAttachments? {
        get { self[TranscriptAttachmentsKey.self] }
        set { self[TranscriptAttachmentsKey.self] = newValue }
    }
}

/// A sent or queued prompt's attachments, under its bubble, in `UserMessage.attachments` order, badged with their token
/// numbers (#130). One 56 pt row however many there are: trailing-aligned while they fit, else scrolling sideways from
/// the first.
struct PromptAttachmentRow: View {
    /// What the row draws: entries with `info`, one per number (first wins), in order.
    nonisolated static func items(_ attachments: [PromptAttachment]?) -> [PromptAttachment] {
        var seen = Set<Int>()
        return (attachments ?? []).filter { $0.info != nil && seen.insert($0.number).inserted }
    }

    nonisolated static func badge(_ attachment: PromptAttachment) -> String { "#\(attachment.number)" }

    nonisolated static func help(for info: AttachmentInfo, missing: Bool) -> String {
        let base = "\(info.name) · \(ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file))"
        return missing ? base + " · " + String(localized: "No longer available", bundle: #bundle) : base
    }

    nonisolated static func accessibilityLabel(for info: AttachmentInfo, attachment: PromptAttachment) -> String {
        "\(info.name), \(badge(attachment))"
    }

    let attachments: [PromptAttachment]
    let rowID: String
    @Environment(\.transcriptAttachments) private var source
    @State private var missing: Set<AttachmentID> = []
    @State private var previewURL: URL?

    var body: some View {
        // Fits: the row hugs its tiles (the layout above puts it against the trailing edge); else it scrolls from the first.
        ViewThatFits(in: .horizontal) {
            tiles.frame(height: PromptBubbleMetrics.attachmentRowHeight)
            ScrollView(.horizontal, showsIndicators: false) { tiles }
                .defaultScrollAnchor(.leading)
                .frame(height: PromptBubbleMetrics.attachmentRowHeight)
        }
        .quickLookPreview($previewURL)
    }

    private var tiles: some View {
        HStack(spacing: Spacing.s) {
            ForEach(Self.items(attachments), id: \.number) { attachment in
                if let info = attachment.info { tile(attachment, info) }
            }
        }
    }

    private func tile(_ attachment: PromptAttachment, _ info: AttachmentInfo) -> some View {
        let isMissing = missing.contains(info.id)
        let canPreview = source?.previewFile != nil
        return Button { open(info) } label: {
            AttachmentTile(
                agent: source?.agent, kind: info.kind, name: info.name, size: info.size, info: info,
                side: PromptBubbleMetrics.attachmentRowHeight, badge: Self.badge(attachment), previews: source?.previews,
                item: attachment.number, isMissing: isMissing, onMissing: { missing.insert(info.id) })
        }
        .buttonStyle(.plain)
        .disabled(!AttachmentTile.isInteractive(isMissing: isMissing, canPreview: canPreview))
        .help(Self.help(for: info, missing: isMissing))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.accessibilityLabel(for: info, attachment: attachment)))
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("prompt-attachment-\(rowID)-\(attachment.number)")
    }

    private func open(_ info: AttachmentInfo) {
        guard let previewFile = source?.previewFile else { return }
        AttachmentQuickLook.show($previewURL) { await previewFile(info) }
    }
}
