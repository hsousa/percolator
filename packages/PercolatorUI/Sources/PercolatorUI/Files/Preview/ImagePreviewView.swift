import CoreGraphics
import SwiftUI

/// An image fitted to the pane with the simulator's zoom rules (`SimulatorZoom`, #476): pinch or the zoom buttons zoom,
/// a drag pans while zoomed, a double click goes back to fit (or to 2× at fit). Decoded off the main actor; new bytes keep
/// the zoom when the image keeps its size. One the platform can't decode reads as binary.
struct ImagePreviewView: View {
    let name: String
    let data: Data
    let size: Int64
    @State private var decoded: Decoded?
    @State private var zoom = SimulatorZoom.fit
    @State private var pinchBase: SimulatorZoom?
    @State private var dragBase: SimulatorZoom?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let inset = Spacing.m

    private struct Decoded {
        let data: Data
        let image: CGImage?
    }

    var body: some View {
        Group {
            if let decoded {
                if let image = decoded.image {
                    picture(image)
                } else {
                    FilesPlaceholderView(placeholder: FilePresentation.undecodableImage(size: size))
                }
            } else {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: data) {
            let data = data
            guard let image = await HighlightedText.cancellable({ FilePresentation.decodeImage(data) }), !Task.isCancelled else { return }
            let previous = decoded?.image
            decoded = Decoded(data: data, image: image)
            if previous?.width != image?.width || previous?.height != image?.height { zoom = .fit }
        }
    }

    private func picture(_ image: CGImage) -> some View {
        GeometryReader { proxy in
            let area = proxy.size
            let content = FilePreviewPresentation.fittedRect(
                imageSize: CGSize(width: image.width, height: image.height), area: area, inset: Self.inset
            )
            let drawn = zoom.apply(content, area: area)
            Image(image, scale: 1, label: Text(verbatim: name))
                .resizable()
                .frame(width: drawn.width, height: drawn.height)
                .position(x: drawn.midX, y: drawn.midY)
                .accessibilityIdentifier("preview-image")
                .frame(width: area.width, height: area.height)
                .contentShape(Rectangle())
                .gesture(magnify(content: content, area: area))
                .simultaneousGesture(pan(content: content, area: area))
                .onTapGesture(count: 2) { animate { zoom = zoom.pans ? .fit : zoom.zoomed(to: 2, anchor: CGPoint(x: area.width / 2, y: area.height / 2), content: content, area: area) } }
                .overlay(alignment: .bottomTrailing) { controls(content: content, area: area) }
                .onChange(of: area) { zoom = zoom.clamped(content: content, area: area) }
        }
        .clipped()
    }

    private func magnify(content: CGRect, area: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let base = pinchBase ?? zoom
                pinchBase = base
                zoom = base.zoomed(by: value.magnification, anchor: value.startLocation, content: content, area: area)
            }
            .onEnded { _ in pinchBase = nil }
    }

    private func pan(content: CGRect, area: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard zoom.pans || dragBase != nil else { return }
                let base = dragBase ?? zoom
                dragBase = base
                zoom = base.panned(by: value.translation, content: content, area: area)
            }
            .onEnded { _ in dragBase = nil }
    }

    private func controls(content: CGRect, area: CGSize) -> some View {
        let buttons = SimulatorZoomButtons.make(zoom: zoom, enabled: true)
        return HStack(spacing: Spacing.xs) {
            zoomButton("Zoom Out", symbol: "minus.magnifyingglass", id: "preview-zoom-out", enabled: buttons.zoomOut) {
                zoom = zoom.zoomedOut(content: content, area: area)
            }
            zoomButton("Fit", symbol: "arrow.down.right.and.arrow.up.left", id: "preview-zoom-fit", enabled: buttons.fit) { zoom = .fit }
            zoomButton("Zoom In", symbol: "plus.magnifyingglass", id: "preview-zoom-in", enabled: buttons.zoomIn) {
                zoom = zoom.zoomedIn(content: content, area: area)
            }
        }
        .buttonStyle(.plain)
        .font(BarSymbol.font)
        .padding(Spacing.xs)
        .background(.regularMaterial, in: Capsule())
        .padding(Spacing.m)
    }

    private func zoomButton(_ title: LocalizedStringKey, symbol: String, id: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button { animate(action) } label: {
            Label { Text(title, bundle: .module) } icon: { Image(systemName: symbol).frame(width: 28, height: 28).contentShape(.rect) }
        }
        .labelStyle(.iconOnly)
        .help(Text(title, bundle: .module))
        .accessibilityLabel(Text(title, bundle: .module))
        .accessibilityIdentifier(id)
        .disabled(!enabled)
    }

    private func animate(_ change: () -> Void) {
        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { change() }
    }
}
