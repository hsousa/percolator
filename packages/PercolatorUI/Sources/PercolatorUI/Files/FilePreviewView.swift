import CoreGraphics
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Files tab's right side: header (relative path, size, actions) and the selected file's content. What shows for
/// each preview state is `FilePresentation.body(for:)`.
struct FilePreviewView: View {
    let preview: FileTreeModel.Preview
    let isChanged: Bool
    let actions: FilesSurfaceView.Actions
    /// Reads the selection again (a failed preview's Retry).
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let header = FilePresentation.header(for: preview) {
                headerView(header)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.background)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("files-preview")
    }

    @ViewBuilder
    private var content: some View {
        switch FilePresentation.body(for: preview) {
        case .loading:
            DelayedProgressView().accessibilityIdentifier("files-preview-loading")
        case let .text(text, truncated):
            FileTextView(text: text, truncated: truncated, path: FilePresentation.header(for: preview)?.path ?? "")
        case let .image(data, size):
            FileImageView(path: FilePresentation.header(for: preview)?.path ?? "", data: data, size: size)
        case .placeholder(let placeholder):
            FilesPlaceholderView(placeholder: placeholder, onRetry: onRetry)
        }
    }

    /// The path's share of a one-line header before it truncates further: below it, the two-line header.
    private static let headerPathWidth: CGFloat = 80

    /// One line where it fits, else the path over its buttons (#784): a narrow side region has no room for a titled button
    /// and the size, and a header wider than the pane widens the whole tab past it.
    private func headerView(_ header: FilePresentation.Header) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                // A small ideal width: a long path truncates, it doesn't decide which header fits.
                pathText(header.path)
                    .frame(minWidth: 0, idealWidth: Self.headerPathWidth, maxWidth: .infinity, alignment: .leading)
                if let size = header.size {
                    Text(verbatim: "· " + size)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .accessibilityLabel(Text(verbatim: size))
                        .accessibilityIdentifier("files-preview-size")
                }
                headerButtons(header.path, compact: false)
            }
            .padding(.horizontal, Spacing.m)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                pathText(header.path)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                HStack(spacing: Spacing.s) { headerButtons(header.path, compact: true) }
            }
            .padding(.horizontal, Spacing.s)
        }
        .buttonStyle(.borderless)
        .padding(.vertical, Spacing.s)
    }

    private func pathText(_ path: String) -> some View {
        Text(verbatim: path)
            .font(.callout.monospaced())
            .lineLimit(1)
            .truncationMode(.head)
            .textSelection(.enabled)
            .help(path)
            .accessibilityIdentifier("files-preview-path")
    }

    @ViewBuilder
    private func headerButtons(_ path: String, compact: Bool) -> some View {
        if isChanged {
            openInDiffButton(path, compact: compact)
        }
        Button(String(localized: "Copy Path", bundle: .module), systemImage: "doc.on.doc") { actions.copyPath(path) }
            .labelStyle(.iconOnly)
            .help(String(localized: "Copy Path", bundle: .module))
            .accessibilityIdentifier("files-copy-path")
        if let reveal = actions.reveal {
            Button(String(localized: "Reveal in Finder", bundle: .module), systemImage: "arrow.up.forward.app") { reveal(path) }
                .labelStyle(.iconOnly)
                .help(String(localized: "Reveal in Finder", bundle: .module))
                .accessibilityIdentifier("files-reveal")
        }
    }

    @ViewBuilder
    private func openInDiffButton(_ path: String, compact: Bool) -> some View {
        let title = String(localized: "Open in Diff", bundle: .module)
        let button = Button(title, systemImage: "plusminus") { actions.openInDiff(path) }
            .accessibilityIdentifier("files-open-in-diff")
        if compact {
            button.labelStyle(.iconOnly).help(title).accessibilityLabel(title)
        } else {
            button.labelStyle(.titleOnly).fixedSize()
        }
    }
}

/// A centred `FilePresentation.Placeholder`, with Retry when it offers one.
struct FilesPlaceholderView: View {
    let placeholder: FilePresentation.Placeholder
    var retryID = "files-preview-retry"
    var onRetry: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label { Text(placeholder.title, bundle: .module) } icon: { Image(systemName: placeholder.symbol) }
        } description: {
            if let description = placeholder.description { Text(verbatim: description) }
        } actions: {
            if placeholder.retry, let onRetry {
                Button(String(localized: "Retry", bundle: .module), action: onRetry).accessibilityIdentifier(retryID)
            }
        }
        .emptyStateFill()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(placeholder.id)
    }
}

/// Text lines with a number gutter: plain at once, then highlighted once over the whole text off the main actor. Which
/// lines show is `FilePreviewLines.shown`/`accept`. Shared by the Files tab and the preview tab (#476), which pass their
/// own ids. A new text of the same path keeps the older lines (and the scroll view, so its offset) until it is drawn.
struct FileTextView: View {
    let text: String
    let truncated: Bool
    let path: String
    let idPrefix: String
    /// What colours it (#1172; canonical, nil = plain): the preview tab's language pop-up, else what the path suggests.
    let language: String?
    /// Lines break at the pane's width (#1172, the preview tab's Wrap); else they run on and the view scrolls sideways.
    let wraps: Bool
    @State private var rendered: FilePreviewLines.Rendered?
    @State private var viewportWidth: CGFloat = 0

    private struct Input: Hashable { let text: String; let path: String; let language: String? }

    init(
        text: String, truncated: Bool, path: String, idPrefix: String = "files-preview", language: PreviewLanguageChoice = .detected,
        wraps: Bool = false
    ) {
        self.text = text
        self.truncated = truncated
        self.path = path
        self.idPrefix = idPrefix
        self.language = PreviewLanguageMenu.resolve(language, path: path)
        self.wraps = wraps
    }

    var body: some View {
        Group {
            if let shown = FilePreviewLines.shown(rendered, path: path, text: text) {
                lines(shown)
            } else {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: Input(text: text, path: path, language: language)) { await render() }
    }

    private func lines(_ rendered: FilePreviewLines.Rendered) -> some View {
        let lines = rendered.lines
        // A lazy stack in a horizontal scroll view has no width of its own, so it gets the widest line's (or the pane's).
        let gutter = DiffFileView.gutterWidth(largestNumber: lines.count)
        let width = CGFloat(rendered.columns) * DiffFileView.codeAdvance + gutter + Spacing.m * 3
        return ScrollView(wraps ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                        Text(verbatim: String(index + 1)).monospacedDigit().foregroundStyle(.tertiary).frame(width: gutter, alignment: .trailing)
                        Text(lines[index].characters.isEmpty ? AttributedString(" ") : lines[index])
                            .fixedSize(horizontal: !wraps, vertical: wraps)
                        Spacer(minLength: 0)
                    }
                    .font(.callout.monospaced())
                    .padding(.horizontal, Spacing.m)
                }
                if rendered.shortened {
                    note(Text("Long lines are shortened.", bundle: .module)).accessibilityIdentifier(idPrefix + "-shortened")
                }
                if truncated {
                    note(Text("Showing the first 1 MiB.", bundle: .module)).accessibilityIdentifier(idPrefix + "-truncated")
                }
            }
            .textSelection(.enabled)
            .frame(width: wraps ? nil : max(viewportWidth, ceil(width) + 1), alignment: .leading)
            .frame(maxWidth: wraps ? .infinity : nil, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(idPrefix + "-text")
    }

    private func note(_ text: Text) -> some View {
        text.font(.caption).foregroundStyle(.secondary).padding(Spacing.m)
    }

    private func render() async {
        let source = text
        let path = path
        let language = language
        let plain = await FilePreviewLines.plain(source, path: path, language: language)
        rendered = FilePreviewLines.accept(plain, over: rendered, path: path, language: language, text: source, cancelled: Task.isCancelled)
        guard plain != nil, !Task.isCancelled else { return }
        let styled = await FilePreviewLines.highlighted(source, path: path, language: language, highlighter: HighlightedText.highlighter)
        rendered = FilePreviewLines.accept(styled, over: rendered, path: path, language: language, text: source, cancelled: Task.isCancelled)
    }
}

/// An image fitted to the pane, decoded (downsampled) off the main actor; one the platform can't decode reads as binary.
private struct FileImageView: View {
    let path: String
    let data: Data
    let size: Int64
    @State private var decoded: Decoded?

    private struct Key: Equatable {
        let path: String
        let data: Data
    }

    private struct Decoded {
        let key: Key
        let image: CGImage?
    }

    var body: some View {
        let key = Key(path: path, data: data)
        Group {
            if let decoded, decoded.key == key {
                if let image = decoded.image {
                    Image(image, scale: 1, label: Text(verbatim: FilesSession.name(of: path)))
                        .resizable()
                        .scaledToFit()
                        .padding(Spacing.m)
                        .accessibilityIdentifier("files-preview-image")
                } else {
                    FilesPlaceholderView(placeholder: FilePresentation.undecodableImage(size: size))
                }
            } else {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: key) {
            let data = data
            guard let image = await HighlightedText.cancellable({ FilePresentation.decodeImage(data) }), !Task.isCancelled else { return }
            decoded = Decoded(key: key, image: image)
        }
    }
}
