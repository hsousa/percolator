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
    /// The PNG over the picture, filling `layout.body` (the device group draws it upright and turns as a whole).
    case image
    /// A dark rounded body behind the picture.
    case bezel(rect: CGRect, cornerRadius: CGFloat)

    static let identifier = "simulator-frame"

    /// What identifies the PNG layer's content (#349): a new frame id is a different picture, so the old one fades out
    /// as the new fades in (a cover <-> inner swap); the rects (resize) and a rotation (the whole group turns) keep it.
    static func imageIdentity(_ layout: SimulatorFrameLayout) -> String { layout.activeFrameID ?? "-" }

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

extension SimulatorFrameDrawing {
    /// The animation for the device group's angle change (#349): a turn (`poseDuration` > 0) eases; otherwise
    /// `current`, the transaction's own, is left alone (the first angle, Reduce Motion).
    static func layoutAnimation(poseDuration: TimeInterval, current: Animation?) -> Animation? {
        guard poseDuration.isFinite, poseDuration > 0 else { return current }
        return .easeInOut(duration: poseDuration)
    }
}

/// Which of a device's frames to load while its frame shows (#349, pure): every frame not yet cached, the active one
/// first, deduped, at most the cache's `limit` (a foldable's other screen is at hand before the first swap, so the
/// stand-in bezel never flashes).
enum SimulatorFramePrefetch {
    static func plan(frameIDs: [String], active: String?, cached: [String]) -> [String] {
        var ordered: [String] = []
        for id in (active.flatMap { frameIDs.contains($0) ? [$0] : [] } ?? []) + frameIDs where !ordered.contains(id) {
            ordered.append(id)
        }
        return ordered.prefix(SimulatorFrameImageCache<Int>.limit).filter { !cached.contains($0) }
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

/// The device group (#349): the picture inside its device frame, laid out UPRIGHT (`group.upright`, body at the
/// origin) and turned/scaled as one unit (`rotationEffect` by the cumulative `SimulatorRotationTracker` angle, then
/// `scaleEffect(group.scale)`, centred in `group.available`). `screen` is placed at the upright screen rect and clipped
/// to its corner radius; the frame PNG (loaded through `loadImage`) is laid over it upright, or a drawn bezel behind it.
/// Only a turn animates (the transform, in the pose transaction); a layout change (fold swap, frame toggle, resize)
/// snaps every rect (the picture's platform view frame can't ease, so nothing around it does) and the frame layers cross-fade
/// (transitions carry their own `Motion.toggle`). Nothing here takes hits: the touch layer sits outside the group.
/// A foldable's inner screen (`fold`, #292) is drawn twice: the device masked to its stationary half (with `screen`, the
/// one accessibility element) and masked to its moving half (with `mirror`, hidden from accessibility), each turned
/// about the hinge by its share of the bend (`SimulatorFoldEffect`); past upright the stack travels to where the cover will be (`SimulatorFoldTravel`).
/// Both are always there while the inner screen is drawn, so a bend eases from where it is. `pending` dims and blurs
/// the picture (the worker still lights the other screen).
struct SimulatorFramedScreen<Screen: View>: View {
    let group: SimulatorDeviceGroup
    let showsFrame: Bool
    /// The device's frame named by `group.upright.activeFrameID` (nil: none).
    let frame: SimulatorFrame?
    /// All the device's frames (prefetched while the frame shows).
    var allFrames: [SimulatorFrame] = []
    let deviceName: String
    let loadImage: @MainActor (SimulatorFrame) async -> Data?
    /// Seconds the group turns when its angle changes (a rotate, #349; 0 = at once: Reduce Motion, the first layout).
    var poseDuration: TimeInterval = 0
    /// The inner screen's fold (#292); nil = drawn whole.
    var fold: SimulatorFoldLook?
    /// The picture again, for the moving half (nil: that half shows black).
    var mirror: AnyView?
    /// The drawn screen isn't lit yet: the picture is dimmed and blurred.
    var pending = false
    /// Paces `SimulatorFrameImageLoader`'s retries (tests: `ManualClock`).
    var clock: any Clock<Duration> = ContinuousClock()
    /// Told the id of the frame whose PNG is drawn, nil while none is (loading, failed, no frame) (#1371: frame buttons).
    var onDrawnImage: (@MainActor (String?) -> Void)?
    @ViewBuilder let screen: () -> Screen
    @State private var images = SimulatorFrameImageCache<PlatformImage>()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Cumulative group angle (class-free value in `@State`, mutated while asked: idempotent per rotation).
    @State private var rotation = SimulatorRotationTracker()

    var body: some View {
        let layout = group.upright
        let image = images[layout.activeFrameID]
        let angle = rotationAngle()
        let drawing = SimulatorFrameDrawing.make(layout: layout, showsFrame: showsFrame, imageLoaded: image != nil,
                                                 deviceName: deviceName)
        let value = SimulatorFrameDrawing.accessibilityValue(drawing, layout: layout)
        ZStack(alignment: .topLeading) {
            // Always this one view (fold or not): the picture's platform view must never be rebuilt.
            device(layout: layout, drawing: drawing, image: image, value: value) { screen() }
                .modifier(SimulatorFoldEffect(bend: fold?.bend ?? 0, target: fold?.bend ?? 0, half: .stationary,
                                              geometry: fold?.geometry, screenCorners: layout.screenCorners))
            if let fold {
                device(layout: layout, drawing: drawing, image: image, value: value) {
                    if let mirror { mirror } else { Color.black }
                }
                .modifier(SimulatorFoldEffect(bend: fold.bend, target: fold.bend, half: .moving, geometry: fold.geometry,
                                              screenCorners: layout.screenCorners))
                .accessibilityHidden(true)
            }
        }
        .frame(width: layout.body.width, height: layout.body.height, alignment: .topLeading)
        .modifier(SimulatorFoldTravel(bend: fold?.bend ?? 0, geometry: fold?.geometry, closedScale: fold?.closedScale ?? 1))
        .rotationEffect(.degrees(angle))
        .scaleEffect(group.scale)
        // A layout change snaps (inner: wins over the turn's below when both change; they never do together).
        .transaction(value: layout) { $0.animation = nil }
        // A turn eases the transform; 0 leaves the transaction's own animation alone.
        .transaction(value: angle) { $0.animation = SimulatorFrameDrawing.layoutAnimation(poseDuration: poseDuration, current: $0.animation) }
        .frame(width: group.available.width, height: group.available.height)
        .task(id: showsFrame ? allFrames.map(\.id) + [frame?.id ?? "-"] : nil) { await load() }
        .onChange(of: drawing == .image ? layout.activeFrameID : nil, initial: true) { _, id in onDrawnImage?(id) }
    }

    /// One drawing of the device (bezel or PNG around `picture`) at the upright layout.
    private func device<Picture: View>(layout: SimulatorFrameLayout, drawing: SimulatorFrameDrawing, image: PlatformImage?,
                                       value: String, @ViewBuilder picture: () -> Picture) -> some View {
        let fade = AnyTransition.opacity.animation(Motion.toggle(reduceMotion: reduceMotion))
        return ZStack(alignment: .topLeading) {
            if case .bezel(let rect, let radius) = drawing {
                // The stand-in for a frame image follows the screen's own corners; the other bezels are even.
                SimulatorBezel(corners: layout.usesImage
                    ? layout.screenCorners.map { $0 + Double(layout.screen.minX - rect.minX) }
                    : .uniform(Double(radius)))
                    .frame(width: rect.width, height: rect.height)
                    .frameAccessibility(value)
                    .position(x: rect.midX, y: rect.midY)
                    .transition(fade)
            }
            if drawing == .image {
                // Black under the picture, a point wider than the opening (the PNG's bezel covers the overshoot): an
                // aspect-fit or rounding gap between the picture and the opening shows black, never the window behind.
                SimulatorScreenShape(corners: layout.screenCorners.map { $0 + 1 })
                    .fill(Color.black)
                    .frame(width: layout.screen.width + 2, height: layout.screen.height + 2)
                    .position(x: layout.screen.midX, y: layout.screen.midY)
                    .allowsHitTesting(false)
                    .transition(fade)
            }
            picture()
                .frame(width: layout.screen.width, height: layout.screen.height)
                .blur(radius: pending ? SimulatorFold.maxBlur : 0)
                .overlay { Color.black.opacity(pending ? 0.45 : 0).allowsHitTesting(false) }
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: pending)
                .clipShape(SimulatorScreenShape(corners: layout.screenCorners))
                .position(x: layout.screen.midX, y: layout.screen.midY)
            if drawing == .image, let image {
                SimulatorFrameImage(image: image, size: layout.body.size)
                    .frameAccessibility(value)
                    .position(x: layout.body.midX, y: layout.body.midY)
                    // `.id` first, `.transition` on the view carrying it: a new identity removes the old view (fade out)
                    // and inserts the new one (fade in).
                    .id(SimulatorFrameDrawing.imageIdentity(layout))
                    .transition(fade)
            }
        }
    }

    private func rotationAngle() -> Double {
        var tracker = rotation
        let angle = tracker.angle(for: group.degrees)
        if tracker.last != rotation.last || tracker.angle != rotation.angle {
            // `body` must not write state: apply after this pass (the first call per rotation change).
            DispatchQueue.main.async { rotation = tracker }
        }
        return angle
    }

    /// Loads the active frame, then the device's others (`SimulatorFramePrefetch`), each through the bounded retry
    /// (`SimulatorFrameImageLoader`): undecodable bytes (or none) keep the drawn bezel and are asked again; nothing is
    /// cached for them, so the next show asks again after the retries gave up.
    private func load() async {
        guard showsFrame else { return }
        var byID = Dictionary(allFrames.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let frame { byID[frame.id] = frame }
        let plan = SimulatorFramePrefetch.plan(frameIDs: allFrames.map(\.id) + (frame.map { [$0.id] } ?? []),
                                               active: frame?.id, cached: images.ids)
        for id in plan {
            guard let target = byID[id], !Task.isCancelled else { return }
            let image = await SimulatorFrameImageLoader.load(
                clock: clock, ask: { await loadImage(target) },
                decode: { PlatformImage.decoded($0) })
            guard let image, !Task.isCancelled else { continue }
            images.insert(image, for: id)
        }
    }
}

/// The device masked to one half (`SimulatorFold.Geometry.drawnRect`: the stationary one goes on a little under the
/// moving one, so no line shows at the hinge) and turned about the hinge in perspective by its share of the fold's `bend` (`SimulatorFold.bends`,
/// `transform`); the moving half also goes black past upright (its back) and blurs while it moves. Eases with `bend`;
/// `target` is where it is headed (blur reference). No geometry: the whole device, as is. The shade darkens the drawn device itself
/// (`brightness`: transparent canvas around the PNG stays clear) and lays black over the screen (the picture is a
/// platform view the filter may not reach), clipped to the half.
struct SimulatorFoldEffect: ViewModifier, Animatable {
    var bend: Double
    let target: Double
    let half: SimulatorFold.Half
    let geometry: SimulatorFold.Geometry?
    let screenCorners: SimulatorCornerRadii

    nonisolated var animatableData: Double {
        get { bend }
        set { bend = newValue }
    }

    func body(content: Content) -> some View {
        let geometry = geometry ?? SimulatorFold.Geometry(body: .zero, screen: .zero)
        let bends = SimulatorFold.bends(self.geometry == nil ? 0 : bend)
        let moving = half == .moving
        let tilt = moving ? bends.moving : bends.stationary
        let shade = SimulatorFold.shade(bend: tilt)
        let screen = geometry.screen, region = geometry.rect(half)
        // nil without a fold: the mask fills the content (always this one mask, the picture is never rebuilt).
        let drawn = self.geometry?.drawnRect(half, bend: bend)
        content
            .mask(alignment: .topLeading) {
                Rectangle()
                    .frame(width: drawn.map { max($0.width, 0) }, height: drawn.map { max($0.height, 0) })
                    .offset(x: drawn?.minX ?? 0, y: drawn?.minY ?? 0)
            }
            .brightness(-shade)
            .overlay(alignment: .topLeading) {
                SimulatorScreenShape(corners: screenCorners)
                    .fill(Color.black.opacity(shade))
                    .frame(width: screen.width, height: screen.height)
                    .offset(x: screen.minX, y: screen.minY)
                    .mask(alignment: .topLeading) {
                        Rectangle().frame(width: max(region.width, 0), height: max(region.height, 0)).offset(x: region.minX, y: region.minY)
                    }
                    .allowsHitTesting(false)
            }
            .blur(radius: moving ? SimulatorFold.blur(bend: bend, target: target) : 0)
            .projectionEffect(ProjectionTransform(tilt > 0 ? SimulatorFold.transform(geometry, bend: tilt, half: half)
                                                            : CATransform3DIdentity))
    }
}

/// Past upright the folded stack moves and scales toward where the cover is drawn (`SimulatorFold.travel`); eases with
/// `bend`. No geometry: nothing.
struct SimulatorFoldTravel: ViewModifier, Animatable {
    var bend: Double
    let geometry: SimulatorFold.Geometry?
    let closedScale: CGFloat

    nonisolated var animatableData: Double {
        get { bend }
        set { bend = newValue }
    }

    func body(content: Content) -> some View {
        let travel = geometry.map { SimulatorFold.travel($0, bend: bend, closedScale: closedScale) } ?? (offset: .zero, scale: 1)
        content
            .offset(travel.offset)
            .scaleEffect(travel.scale)
    }
}

/// The fallback body: a dark rounded slab with a thin highlight edge. The Dynamic Island is never drawn (the picture
/// shows the device's own).
struct SimulatorBezel: View {
    let corners: SimulatorCornerRadii

    var body: some View {
        let shape = SimulatorScreenShape(corners: corners)
        shape.fill(Color(white: 0.08))
            .overlay { shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1) }
            .allowsHitTesting(false)
    }
}

/// The frame PNG, drawn upright to fill `size` (its screen opening is transparent over the picture; the group turns it).
struct SimulatorFrameImage: View {
    let image: PlatformImage
    let size: CGSize

    var body: some View {
        Image(platformImage: image)
            .resizable()
            .interpolation(.high)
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
