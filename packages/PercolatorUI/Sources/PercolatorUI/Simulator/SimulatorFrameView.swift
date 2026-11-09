#if os(macOS)
import AppKit
#endif
import CoreGraphics
import PercolatorProtocol
import SwiftUI

/// What the frame layer draws for a `SimulatorFrameLayout` (#351, pure): nothing (frame hidden, or no frame to draw),
/// the frame PNG over the picture, or a drawn bezel behind it (no frame for the device, or its PNG isn't loaded / didn't
/// decode).
enum SimulatorFrameDrawing: Equatable {
    case none
    /// The PNG over the picture, filling `layout.body` turned by `layout.imageRotation`.
    case image
    /// A dark rounded body behind the picture.
    case bezel(rect: CGRect, cornerRadius: CGFloat)

    static let identifier = "simulator-frame"

    /// `imageLoaded`: the decoded PNG for `layout.activeFrameID` is at hand.
    static func make(layout: SimulatorFrameLayout, showsFrame: Bool, imageLoaded: Bool, deviceName: String) -> Self {
        guard showsFrame, layout.screen.width > 0, layout.screen.height > 0, layout.body != layout.screen else { return .none }
        if layout.usesImage {
            if imageLoaded { return .image }
            // The image layout's body is the whole canvas (padding, buttons): draw the fallback's bezel around the screen,
            // never past `body` (a thin PNG margin would push it into the bars' insets): the outset is the profile's bezel
            // capped by the screen's smallest gap to the body's edges, so the stand-in stays even all round.
            let short = min(layout.screen.width, layout.screen.height)
            let gaps = [layout.screen.minX - layout.body.minX, layout.body.maxX - layout.screen.maxX,
                        layout.screen.minY - layout.body.minY, layout.body.maxY - layout.screen.maxY]
            let bezel = max(0, min(SimulatorFrameLayout.profile(for: deviceName).bezel * short, gaps.min() ?? 0))
            return .bezel(rect: layout.screen.insetBy(dx: -bezel, dy: -bezel), cornerRadius: layout.screenCornerRadius + bezel)
        }
        return .bezel(rect: layout.body, cornerRadius: layout.bodyCornerRadius)
    }

    /// The frame element's accessibility value, naming what is drawn: `image:<id>` (the daemon's PNG is decoded and
    /// drawn), `bezel:<id>` (the stand-in bezel while that frame's PNG is missing, loading or undecodable), `fallback`
    /// (the device has no frame: the profile's bezel), `none` (nothing drawn; the element is then absent).
    static func accessibilityValue(_ drawing: Self, layout: SimulatorFrameLayout) -> String {
        switch drawing {
        case .none: "none"
        case .image: "image:\(layout.activeFrameID ?? "")"
        case .bezel: layout.usesImage ? "bezel:\(layout.activeFrameID ?? "")" : "fallback"
        }
    }
}

/// The last few decoded frame images by frame id (#351): a foldable's pose swap (cover ↔ inner) finds the other one
/// decoded, so the stand-in bezel never flashes. Oldest dropped past `limit`.
struct SimulatorFrameImageCache<Image> {
    static var limit: Int { 4 }
    private(set) var entries: [(id: String, image: Image)] = []

    subscript(id: String?) -> Image? { id.flatMap { id in entries.first { $0.id == id }?.image } }

    var ids: [String] { entries.map(\.id) }

    /// Stores `image` for `id` as the newest (replacing an older one for that id).
    mutating func insert(_ image: Image, for id: String) {
        entries.removeAll { $0.id == id }
        entries.append((id, image))
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
    }
}

/// Loads one frame image with a bounded retry (#351, pure over the clock): asks `ask`, and while it answers nothing
/// decodable (nil: the daemon had no PNG yet, a fetch evicted under a waiter, a dropped link; or undecodable bytes) asks
/// again after each of `retryDelays` (1 s, 2 s, 4 s: 4 asks in all), then gives up (nil: the stand-in bezel stays until
/// the frame id changes or the frame is shown again). Cancellation (the view's task: id change, hide, disappear) ends it
/// at once with nil, no further ask.
enum SimulatorFrameImageLoader {
    static let retryDelays: [Duration] = [.seconds(1), .seconds(2), .seconds(4)]

    @MainActor static func load<Image>(
        clock: any Clock<Duration>, delays: [Duration] = retryDelays,
        ask: () async -> Data?, decode: (Data) -> Image?
    ) async -> Image? {
        for attempt in 0...delays.count {
            if attempt > 0 {
                do { try await clock.sleep(for: delays[attempt - 1]) } catch { return nil }
            }
            guard !Task.isCancelled else { return nil }
            let data = await ask()
            guard !Task.isCancelled else { return nil }
            if let image = data.flatMap(decode) { return image }
        }
        return nil
    }
}

#if os(macOS)
/// The picture inside its device frame (#351): `screen` is placed at `layout.screen` and clipped to its corner radius;
/// the frame PNG (loaded through `loadImage`) is laid over it, or a drawn bezel behind it. The frame never takes hits
/// (the picture's input layer is inside `screen`, covering only the screen rect). Show/hide animates (`Motion.toggle`).
struct SimulatorFramedScreen<Screen: View>: View {
    let layout: SimulatorFrameLayout
    let showsFrame: Bool
    /// The device's frame named by `layout.activeFrameID` (nil: none).
    let frame: SimulatorFrame?
    let deviceName: String
    let loadImage: @MainActor (SimulatorFrame) async -> Data?
    /// Paces `SimulatorFrameImageLoader`'s retries (tests: `ManualClock`).
    var clock: any Clock<Duration> = ContinuousClock()
    @ViewBuilder let screen: () -> Screen
    @State private var images = SimulatorFrameImageCache<NSImage>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let image = images[layout.activeFrameID]
        let drawing = SimulatorFrameDrawing.make(layout: layout, showsFrame: showsFrame, imageLoaded: image != nil,
                                                 deviceName: deviceName)
        let value = SimulatorFrameDrawing.accessibilityValue(drawing, layout: layout)
        ZStack(alignment: .topLeading) {
            if case .bezel(let rect, let radius) = drawing {
                SimulatorBezel(cornerRadius: radius)
                    .frame(width: rect.width, height: rect.height)
                    .frameAccessibility(value)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(.opacity)
            }
            if drawing == .image {
                // Black under the picture, a point wider than the opening (the PNG's bezel covers the overshoot): an
                // aspect-fit or rounding gap between the picture and the opening shows black, never the window behind.
                RoundedRectangle(cornerRadius: layout.screenCornerRadius + 1, style: .continuous)
                    .fill(Color.black)
                    .frame(width: layout.screen.width + 2, height: layout.screen.height + 2)
                    .position(x: layout.screen.midX, y: layout.screen.midY)
                    .allowsHitTesting(false)
            }
            screen()
                .frame(width: layout.screen.width, height: layout.screen.height)
                .clipShape(RoundedRectangle(cornerRadius: layout.screenCornerRadius, style: .continuous))
                .position(x: layout.screen.midX, y: layout.screen.midY)
            if drawing == .image, let image {
                SimulatorFrameImage(image: image, size: layout.body.size, rotation: layout.imageRotation)
                    .frameAccessibility(value)
                    .position(x: layout.body.midX, y: layout.body.midY)
                    .transition(.opacity)
            }
        }
        // Only the person's toggle animates: a resize or a pose change re-lays out at once.
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsFrame)
        .task(id: showsFrame ? frame?.id : nil) { await load() }
    }

    /// Undecodable bytes (or none) keep the drawn bezel and are asked again (bounded, `SimulatorFrameImageLoader`);
    /// nothing is cached for them, so the next show asks again after the retries gave up.
    private func load() async {
        guard showsFrame, let frame, images[frame.id] == nil else { return }
        let image = await SimulatorFrameImageLoader.load(
            clock: clock, ask: { await loadImage(frame) },
            decode: { data in NSImage(data: data).flatMap { $0.isValid ? $0 : nil } })
        guard let image, !Task.isCancelled else { return }
        images.insert(image, for: frame.id)
    }
}

/// The fallback body: a dark rounded slab with a thin highlight edge. The Dynamic Island is never drawn (the picture
/// shows the device's own).
struct SimulatorBezel: View {
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color(white: 0.08))
            .overlay { shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1) }
            .allowsHitTesting(false)
    }
}

/// The frame PNG, turned clockwise by `rotation` to fill `size` (its screen opening is transparent over the picture).
struct SimulatorFrameImage: View {
    let image: NSImage
    let size: CGSize
    let rotation: Int

    var body: some View {
        let upright = (rotation / 90).isMultiple(of: 2)
        Image(nsImage: image)
            .resizable()
            .interpolation(.high)
            .frame(width: upright ? size.width : size.height, height: upright ? size.height : size.width)
            .rotationEffect(.degrees(Double(rotation)))
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
    }
}

private extension View {
    /// The frame's one accessibility element (static text: an `.ignore` group's value reads "" in XCUITest).
    func frameAccessibility(_ value: String) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Device frame", bundle: #bundle))
            .accessibilityValue(Text(verbatim: value))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier(SimulatorFrameDrawing.identifier)
    }
}
#endif
