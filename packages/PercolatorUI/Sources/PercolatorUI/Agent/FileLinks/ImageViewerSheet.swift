import ImageIO
import PercolatorClient
import SwiftUI
import UniformTypeIdentifiers

/// The transcript's picture viewer (#477): an inline image or a tool result's picture, sized to the picture fitted to the
/// window (`ImageViewerLayout`), zoom and pan (`ImagePreviewView`), Copy, Save…, Open in sidebar (only with a path), Esc
/// or Space closes. A file is read fresh through the daemon when the sheet opens.
public struct ImageViewerSheet: View {
    let item: ImageViewerItem
    let files: TranscriptFiles
    @State private var state: LoadState = .loading
    @State private var exporting = false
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
        VStack(spacing: 0) {
            toolbar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("image-viewer")
    }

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
            iconButton("Save…", symbol: "square.and.arrow.down", id: "image-viewer-save") { exporting = true }
                .disabled(data == nil)
            if let path = item.path {
                iconButton("Open in Sidebar", symbol: "sidebar.right", id: "image-viewer-open-sidebar") {
                    files.openInSidebar(path)
                }
            }
            Button(String(localized: "Done", bundle: .module)) { dismiss() }
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("image-viewer-close")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, Spacing.m)
        .frame(height: ImageViewerLayout.toolbarHeight)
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
        case .file(let path):
            do {
                let data = try await files.read(path)
                guard !Task.isCancelled else { return }
                state = .loaded(data, pixels: ImageViewerLayout.pixelSize(of: data))
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(ErrorMessage.text(for: error))
            }
        }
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
