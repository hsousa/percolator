import ImageIO
import PercolatorClient
import SwiftUI
import UniformTypeIdentifiers

/// The transcript's picture viewer (#477): an inline image or a tool result's picture, sized to the picture fitted to the
/// window (`ImageViewerLayout`), zoom and pan (`ImagePreviewView`), Copy, Save…, Open in sidebar (only with a path), Esc
/// or Space closes. A file is read fresh through the daemon when the sheet opens. On iOS (#479, `ImageViewerChrome`) it
/// fills the screen, Share replaces Save… and Open names a tab.
public struct ImageViewerSheet: View {
    let item: ImageViewerItem
    let files: TranscriptFiles
    @State private var state: LoadState = .loading
    @State private var exporting = false
    /// The loaded picture as a file for Share (touch); its folder goes with the sheet.
    @State private var shared: URL?
    @State private var export = SharedFileExport()
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    enum LoadState {
        case loading
        case loaded(Data, pixels: CGSize?)
        case failed(String)
    }

    public init(item: ImageViewerItem, files: TranscriptFiles) {
        self.item = item
        self.files = files
    }

    public var body: some View {
        // The window as it was when clicked (`ImageViewerItem.window`), never read again while the sheet is up.
        let size = ImageViewerLayout.sheetSize(imagePixels: pixels, window: item.window)
        let fills = chrome.fillsScreen
        VStack(spacing: 0) {
            toolbar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: fills ? nil : size.width, height: fills ? nil : size.height)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .defaultFocus($focused, true)
        .onKeyPress(.space) {
            dismiss()
            return .handled
        }
        .fileExporter(
            isPresented: $exporting, document: ImageFileDocument(data: data ?? Data()), contentType: contentType,
            defaultFilename: item.name
        ) { files.saved($0) }
        .alert(
            String(localized: "Couldn't Save", bundle: #bundle),
            isPresented: Binding(get: { files.saveFailure != nil }, set: { if !$0 { files.saveFailure = nil } })
        ) {
            Button(String(localized: "OK", bundle: #bundle)) { files.saveFailure = nil }
                .accessibilityIdentifier("image-viewer-save-failed-ok")
        } message: {
            Text(files.saveFailure ?? "")
        }
        .task(id: item.id) { await load() }
        .onDisappear { [export] in export.removeAll() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("image-viewer")
    }

    private var chrome: ImageViewerChrome { .here(path: item.path) }

    private var data: Data? {
        if case .loaded(let data, _) = state { return data }
        return nil
    }

    private var pixels: CGSize? {
        if case .loaded(_, let pixels) = state { return pixels }
        return nil
    }

    private var contentType: UTType {
        item.path.flatMap { UTType(filenameExtension: ($0 as NSString).pathExtension) } ?? data.flatMap(ImageViewerLayout.type(of:)) ?? .png
    }

    @ViewBuilder private var content: some View {
        switch state {
        case .loading:
            DelayedProgressView()
        case let .loaded(data, _):
            ImagePreviewView(name: item.name, data: data, size: Int64(data.count))
        case .failed(let message):
            ContentUnavailableView {
                Label { Text("Image unavailable", bundle: .module) } icon: { Image(systemName: "photo.badge.exclamationmark") }
            } description: {
                Text(verbatim: message)
            }
            .emptyStateFill()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("image-viewer-failed")
        }
    }

    private var toolbar: some View {
        HStack(spacing: Spacing.m) {
            Text(verbatim: item.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .help(Text(verbatim: item.path ?? item.name))
                .accessibilityIdentifier("image-viewer-name")
            Spacer(minLength: Spacing.m)
            iconButton("Copy", symbol: "doc.on.doc", id: "image-viewer-copy") {
                if let data { PlatformServices.copyImage(data) }
            }
            .disabled(data == nil)
            if chrome.saves {
                iconButton("Save…", symbol: "square.and.arrow.down", id: "image-viewer-save") { exporting = true }
                    .disabled(data == nil)
            }
            if chrome.shares { share }
            if let path = item.path, let title = chrome.openTitle {
                Button { files.openInSidebar(path) } label: {
                    Label { Text(verbatim: title) } icon: { Image(systemName: "sidebar.right") }
                }
                .labelStyle(.iconOnly)
                .help(Text(verbatim: title))
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityIdentifier("image-viewer-open-sidebar")
            }
            Button(String(localized: "Done", bundle: .module)) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("image-viewer-close")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .frame(height: ImageViewerLayout.toolbarHeight)
    }

    /// The share sheet over the loaded picture's file; disabled until it is written.
    @ViewBuilder private var share: some View {
        let label = Label { Text("Share", bundle: .module) } icon: { Image(systemName: "square.and.arrow.up") }
        Group {
            if let shared {
                ShareLink(item: shared) { label }
            } else {
                Button {} label: { label }.disabled(true)
            }
        }
        .labelStyle(.iconOnly)
        .help(Text("Share", bundle: .module))
        .accessibilityLabel(Text("Share", bundle: .module))
        .accessibilityIdentifier("image-viewer-share")
    }

    private func iconButton(_ title: LocalizedStringKey, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label { Text(title, bundle: .module) } icon: { Image(systemName: symbol) }
        }
        .labelStyle(.iconOnly)
        .help(Text(title, bundle: .module))
        .accessibilityLabel(Text(title, bundle: .module))
        .accessibilityIdentifier(id)
    }

    private func load() async {
        switch item.source {
        case let .picture(data, _):
            state = .loaded(data, pixels: ImageViewerLayout.pixelSize(of: data))
            await writeShared(data)
        case .file(let path):
            do {
                let data = try await files.read(path)
                guard !Task.isCancelled else { return }
                state = .loaded(data, pixels: ImageViewerLayout.pixelSize(of: data))
                await writeShared(data)
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(ErrorMessage.text(for: error))
            }
        }
    }
}

extension ImageViewerSheet {
    /// Writes the picture for Share (touch only), off the main actor, named as its file (a picture without one: "Picture"
    /// plus its type's extension).
    private func writeShared(_ data: Data) async {
        guard chrome.shares else { return }
        let name = item.path.map(SharedFileExport.fileName)
            ?? ImageViewerLayout.type(of: data)?.preferredFilenameExtension.map { "\(item.name).\($0)" } ?? item.name
        let url = try? await Task.detached { [export] in try export.write(data, name: name) }.value
        guard !Task.isCancelled else {
            // The sheet went meanwhile (its folder already removed): drop what was written after.
            if let url { export.remove(url) }
            return
        }
        shared = url
    }
}

extension ImageViewerLayout {
    /// The picture's pixel size from its header (orientation applied), without decoding it.
    nonisolated static func pixelSize(of data: Data) -> CGSize? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double, let height = properties[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// The picture's type from its bytes, for Save… when there is no path.
    nonisolated static func type(of data: Data) -> UTType? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let identifier = CGImageSourceGetType(source) else { return nil }
        return UTType(identifier as String)
    }
}

/// The bytes Save… writes, as they are.
struct ImageFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.image, .pdf]
    let data: Data

    init(data: Data) { self.data = data }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

#if os(iOS)
/// The viewer's zoom source on iOS (#479): a clear view where the tapped picture is drawn (`TranscriptFiles.zoomSource`,
/// window coordinates), kept after the sheet goes so it zooms back into it. Takes no touches.
struct ImageViewerZoomAnchor: View {
    let source: ImageViewerItem.ZoomSource?
    let namespace: Namespace.ID

    var body: some View {
        GeometryReader { proxy in
            if let source {
                let origin = proxy.frame(in: .global).origin
                Color.clear
                    .frame(width: source.frame.width, height: source.frame.height)
                    .matchedTransitionSource(id: source.id, in: namespace)
                    .offset(x: source.frame.minX - origin.x, y: source.frame.minY - origin.y)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
#endif
