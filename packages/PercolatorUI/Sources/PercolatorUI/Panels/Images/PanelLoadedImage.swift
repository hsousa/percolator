import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension EnvironmentValues {
    /// Whether animated images start by themselves; nil: as the system's accessibility settings say (tests set it).
    @Entry var panelAnimationsStart: Bool?
}

/// A remote image that arrived: a click opens the viewer, or follows the link it is; an animation loops while it is seen.
struct PanelLoadedImage: View {
    let image: MarkdownRemoteImage
    let entry: PanelImageEntry
    let data: Data
    let isVisible: Bool
    let size: CGSize?
    let runner: PanelActionRunner
    /// Held while on screen; `PanelImagePictures` keeps it a while longer.
    @State private var picture: PanelImagePicture?
    @State private var player = PanelImagePlayer()
    /// The person pressed Play where animations don't start by themselves.
    @State private var plays = false
    @State private var viewer: TranscriptFiles?
    @Environment(\.openURL) private var openURL
    @Environment(\.panelGeometry) private var geometry
    @Environment(\.linkHoverDestination) private var bubble
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityPlayAnimatedImages) private var playsAnimatedImages
    @Environment(\.panelAnimationsStart) private var animationsStart
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    #endif

    private struct Drawing: Hashable {
        let key: String
        let isVisible: Bool
    }

    private var key: String { "\(entry.id)-\(entry.generation)" }
    private var name: String { PanelImageText.name(alt: image.alt, host: entry.host ?? "") }
    private var startsAlone: Bool { animationsStart ?? (!reduceMotion && playsAnimatedImages) }

    private var isActive: Bool {
        #if os(iOS)
        scenePhase == .active
        #else
        true
        #endif
    }

    var body: some View {
        let picture = picture ?? PanelImagePictures.shared.cached(key)
        ZStack {
            if let picture {
                button(picture)
                if picture.isAnimated, !startsAlone { playButton }
            } else {
                room
            }
        }
        .task(id: Drawing(key: key, isVisible: isVisible)) { await draw() }
        .onChange(of: isActive && isVisible && picture?.isAnimated == true && (startsAlone || plays), initial: true) { _, goes in
            if goes { player.play(data) } else { player.stop() }
        }
        .onDisappear {
            player.stop()
            bubble?.hover(nil, by: player)
        }
        .modifier(PanelImageViewer(files: viewer))
    }

    /// Its place until it is decoded.
    @ViewBuilder private var room: some View {
        let shape = RoundedRectangle(cornerRadius: geometry.cardCornerRadius).fill(.quinary)
        if let size {
            shape.aspectRatio(size, contentMode: .fit).frame(maxWidth: size.width).accessibilityHidden(true)
        } else {
            PanelImageBoxLayout(size: nil) { ProgressView().controlSize(.small).padding(Spacing.l) }.background { shape }
        }
    }

    private func button(_ picture: PanelImagePicture) -> some View {
        let size = size ?? picture.pixels
        return Button {
            if let link = image.link { openURL(link) } else { view() }
        } label: {
            Image(player.frame ?? picture.image, scale: 1, label: Text(verbatim: name))
                .resizable()
                .aspectRatio(size, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: geometry.cardCornerRadius))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: size.width)
        #if os(macOS)
        .pointerStyle(.link)
        .onHover { inside in
            if let link = image.link { bubble?.hover(inside ? link : nil, by: player) }
        }
        #endif
        .contextMenu {
            if image.link != nil { Button(PanelImageText.view, systemImage: "photo") { view() } }
            Button(PanelImageText.openInBrowser, systemImage: "safari") { openURL(entry.url) }
            Button(PanelImageText.copyAddress, systemImage: "document.on.document") { runner.effects?.copy(entry.url.absoluteString) }
        }
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityIdentifier(PanelIDs.image(entry.url))
    }

    private var playButton: some View {
        Button { plays.toggle() } label: {
            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .frame(minWidth: PanelBarControl.side(geometry), minHeight: PanelBarControl.side(geometry))
                .background(.regularMaterial, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .help(player.isPlaying ? PanelImageText.pause : PanelImageText.play)
        .accessibilityLabel(player.isPlaying ? PanelImageText.pause : PanelImageText.play)
        .accessibilityIdentifier(PanelIDs.playImage(entry.url))
    }

    /// Decodes the data once seen; off screen only the cache keeps the picture.
    private func draw() async {
        guard isVisible else {
            picture = nil
            return
        }
        if let cached = PanelImagePictures.shared.cached(key) {
            picture = cached
        } else {
            let decoded = await PanelImagePicture.decode(data)
            guard !Task.isCancelled else { return }
            guard let decoded else { return runner.model.imageUndrawable(entry) }
            PanelImagePictures.shared.store(decoded, for: key)
            player.reset()
            picture = decoded
        }
        if entry.pixelSize != picture?.pixels { entry.pixelSize = picture?.pixels }
    }

    /// The transcript's viewer, on the data that is here; a saved copy is marked with the host it came from.
    private func view() {
        let origin = entry.host.flatMap { URL(string: "https://\($0)") }
        let files = viewer ?? TranscriptFiles(
            session: runner.model.key.session, thumbnails: TranscriptThumbnails(), open: { _ in }, read: { _ in throw ClientError.unexpectedResponse },
            quarantine: { FileQuarantine(origin: origin) })
        viewer = files
        files.view(.picture(data, path: nil))
    }
}

/// The viewer over the image's window: a sheet on the Mac, the whole screen on touch.
private struct PanelImageViewer: ViewModifier {
    let files: TranscriptFiles?

    func body(content: Content) -> some View {
        let viewing = Binding(get: { files?.viewing }, set: { files?.viewing = $0 })
        #if os(iOS)
        content.fullScreenCover(item: viewing) { item in
            if let files { ImageViewerSheet(item: item, files: files) }
        }
        #else
        content.sheet(item: viewing) { item in
            if let files { ImageViewerSheet(item: item, files: files) }
        }
        #endif
    }
}
