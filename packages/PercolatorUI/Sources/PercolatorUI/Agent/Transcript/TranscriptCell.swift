#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI

/// A row's cell: the row's SwiftUI view in a hosting controller of its own, so the same hosted view that shows the row
/// also measures it (`sizeThatFits` at the column width): a row is hosted once. Reused cells get a new root view whose
/// `.id` is the new row's, so its SwiftUI state starts fresh (kept state lives in `TranscriptRowState`).
final class TranscriptCell: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("transcript-cell")

    private let controller: NSHostingController<TranscriptCellContent>
    /// The natural height the hosted row last laid out at, with the width and content it had.
    var reported: (id: String, version: Int, width: Double, height: Double)?

    var rootView: TranscriptCellContent {
        get { controller.rootView }
        set { controller.rootView = newValue }
    }

    init(rootView: TranscriptCellContent) {
        controller = NSHostingController(rootView: rootView)
        // The table sets the frame; the hosting view must not size itself or add constraints that fight it.
        controller.sizingOptions = []
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier
        clipsToBounds = true
        let hosted = controller.view
        hosted.translatesAutoresizingMaskIntoConstraints = true
        hosted.autoresizingMask = [.width, .height]
        hosted.frame = bounds
        addSubview(hosted)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The row's natural height at `width`; nil when zero or absurd (the row keeps its estimate). A zero height
    /// proposal: the content's outer frame then takes its child's (fixed) height.
    func fittingHeight(width: Double) -> Double? {
        let height = Double(controller.sizeThatFits(in: CGSize(width: width, height: 0)).height)
        return height > 0 && height.isFinite && height <= RowHeightCache.maxHeight ? height : nil
    }
}

/// What a cell hosts: one transcript item with the row insets, laid out at its natural height (top-aligned in a cell
/// that may still have the estimated height) and reporting that height so the table can adopt it.
struct TranscriptCellContent: View {
    let item: TranscriptItem
    let version: Int
    let isLoadingOlder: Bool
    let rowState: TranscriptRowState?
    let retry: (() -> Void)?
    let loadEarlier: () -> Void
    let openTask: ((String) -> Void)?
    let taskKeys: [String: String]
    let messageActionContext: MessageActionContext
    var providerInfo: ProviderInfo?
    /// The host's link previewer for `.linkPreviews` on this cell's root (nil: links open, no preview card).
    var linkPreviewer: LinkPreviewer?
    /// What prompt rows need for attachment thumbnails and Quick Look (nil: icons only).
    var transcriptAttachments: TranscriptAttachments?
    /// File links, inline images and the viewer (#477; nil: file links pass through, images show their caption).
    var transcriptFiles: TranscriptFiles?
    /// The table's Markdown parses (nil: `MarkdownParses.shared`): what an unparsed reply asks and waits on (#629).
    var markdownParses: MarkdownParses?
    /// Where the laid-out size goes (nil for a cell measured once, off the table).
    let report: ((CGSize) -> Void)?

    static let empty = TranscriptCellContent(
        item: .bottom, version: 0, isLoadingOlder: false, rowState: nil, retry: nil, loadEarlier: {}, openTask: nil, taskKeys: [:],
        messageActionContext: MessageActionContext(), providerInfo: nil, linkPreviewer: nil,
        transcriptAttachments: nil, transcriptFiles: nil, report: nil
    )

    var body: some View {
        padded
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in report?(size) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            // Click-to-preview for the row's links (markdown text, tables); nil previewer: links open as before.
            .linkPreviews(linkPreviewer, files: transcriptFiles, item: item.id)
            // A cell is a hosting root of its own: what rows read from the environment is passed on explicitly.
            .environment(\.transcriptRowState, rowState)
            .environment(\.openTask, openTask)
            .environment(\.taskKeysByToolUse, taskKeys)
            .environment(\.messageActionContext, messageActionContext)
            .environment(\.providerInfo, providerInfo)
            .environment(\.linkPreviewer, linkPreviewer)
            .environment(\.transcriptAttachments, transcriptAttachments)
            .environment(\.transcriptFiles, transcriptFiles)
            .environment(\.markdownParses, markdownParses)
            // A cell holds one top-level item, so its prompt or reply gets the action strip.
            .environment(\.messageActionsEnabled, true)
            .environment(\.capsProseWidth, true)
    }

    private var padded: some View {
        itemView
            .padding(.horizontal, Spacing.xxl)
            .padding(.vertical, TranscriptRowInsets.vertical(for: item))
            // The readable column, padding inside it; the cell (and its scroll bar) still spans the pane.
            .contentColumn(alignment: .leading)
            // Its natural height at the cell's width, whatever height the cell has now (it may still be an estimate).
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var itemView: some View {
        switch item {
        case .loadEarlier: LoadEarlierButton(isLoading: isLoadingOlder, action: loadEarlier)
        case .row(let row): TranscriptRowView(row: row, retry: retry).id(row.id)
        case .bottom: Color.clear.frame(height: 0)
        }
    }
}

extension TranscriptRow {
    /// Text still arriving: its view fills in only once shown, so it is measured from its cell, never off screen.
    var isStreaming: Bool {
        switch self {
        case .text(_, _, let streaming, _, _), .thinking(_, _, let streaming): streaming
        default: false
        }
    }
}
#endif
