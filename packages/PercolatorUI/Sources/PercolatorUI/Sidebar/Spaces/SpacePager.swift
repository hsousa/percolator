import PercolatorProtocol
import SwiftUI

/// The sidebar's (iOS: sessions) lists, one per space, on a sideways track (#1581, `SpacePages`): a swipe moves it with the fingers, any
/// other switch slides it. At rest the near ones are built too, parked outside the window: building a List takes long
/// enough to hold a swipe's first frame. With Reduce Motion they fade instead of moving.
public struct SpacePager<Page: View>: View {
    private let model: SpacePagerModel
    private let space: SpaceID?
    private let order: [SpaceID]
    private let landing: () -> SpaceID?
    private let isBuilt: (SpaceID?) -> Bool
    private let page: (SpaceID?) -> Page
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `landing`: the space a swipe is landing on (the scene's); the track goes there before it is `space`.
    /// `isBuilt`: whether a space's list has made its rows: only then is it parked.
    public init(
        model: SpacePagerModel, space: SpaceID?, order: [SpaceID], landing: @escaping () -> SpaceID? = { nil },
        isBuilt: @escaping (SpaceID?) -> Bool = { _ in true },
        @ViewBuilder page: @escaping (SpaceID?) -> Page
    ) {
        self.model = model
        self.space = space
        self.order = order
        self.landing = landing
        self.isBuilt = isBuilt
        self.page = page
    }

    public var body: some View {
        // Unobserved: asked between two pauses, never while drawing.
        // swiftlint:disable:next redundant_discardable_let
        let _ = model.isBuilt = isBuilt
        ZStack {
            ForEach(model.drawn(space, in: order)) { drawn in
                page(drawn.id)
                    .environment(\.sidebarPage, drawn.id)
                    // Beside the shown one it is only a picture.
                    .allowsHitTesting(drawn.id == space)
                    .accessibilityHidden(drawn.id != space)
                    .modifier(SpacePagePlace(model: model, id: drawn.id, slot: drawn.slot, fades: reduceMotion))
                    .transition(.identity)
            }
        }
        .modifier(SpaceTrack(position: model.position, model: model, fades: reduceMotion))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { model.width = $0 }
        .background { SpaceTrackTarget(model: model, space: space, order: order, landing: landing) }
    }
}

/// Sends the track where it should be. Its own view: it reads the landing, which must re-run no List.
private struct SpaceTrackTarget: View {
    let model: SpacePagerModel
    let space: SpaceID?
    let order: [SpaceID]
    let landing: () -> SpaceID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Target: Equatable {
        let space: SpaceID?
        let order: [SpaceID]
        /// Asked again after each slide: a switch in the very moment the fingers lifted changes neither of the above.
        let landings: Int
    }

    var body: some View {
        Color.clear
            .accessibilityHidden(true)
            .onChange(of: Target(space: landing() ?? space, order: order, landings: model.landings), initial: true) { _, target in
                model.show(target.space, in: target.order, reduceMotion: reduceMotion)
            }
    }
}

/// The pager's state: `SpacePages`, handed out so that a moving track re-runs its offset alone, never a List.
@MainActor @Observable public final class SpacePagerModel {
    /// Where the track goes; animated.
    private(set) var position: CGFloat = 0
    public internal(set) var width: CGFloat = 0
    private var pages: [SpacePages.Page] = []
    /// The list just built: in place, unseen, until its table has made its rows (none outside the window).
    private var fresh: SpacePages.Page?
    /// How many slides have arrived.
    public private(set) var landings = 0
    @ObservationIgnored private var state = SpacePages()
    /// Where the track is on screen, mid-slide too.
    @ObservationIgnored var onScreen: CGFloat = 0
    /// The latest slide: an older one's end changes nothing.
    @ObservationIgnored private var latestSlide = 0
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored public var isBuilt: (SpaceID?) -> Bool = { _ in true }
    /// At rest this long before each list is built.
    public static let pause: Duration = .milliseconds(100)
    /// How many more pauses a list gets to make its rows (a window that isn't drawn makes none).
    public static let maxWaits = 20

    public init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

    public func drawn(_ space: SpaceID?, in order: [SpaceID]) -> [SpacePages.Page] {
        // Observed: which ones there are, not where they are.
        _ = pages
        return state.drawn(space, in: order)
    }

    public func show(_ space: SpaceID?, in order: [SpaceID], reduceMotion: Bool) {
        if state.show(space, in: order) {
            slide(Motion.toggle(reduceMotion: reduceMotion) ?? .easeInOut(duration: 0.15))
        } else {
            // Never `follow` while it moves: it would drop the slide, one about to begin too (SwiftUI may ask in between).
            guard !isMoving else {
                if pages != state.pages { pages = state.pages }
                return
            }
            if pages != state.pages || position != state.position { follow() }
            prepare()
        }
    }

    /// The fingers moved or lifted. `chose` gets the space they let go for once the slide is on its way: told before,
    /// a host that redraws first (iOS) loses the slide. Dragged the whole way it is over at once: then before. `landed` runs when the track is there: showing the space (its workspace too) takes several frames,
    /// which would hold the slide as the fingers lift.
    public func pan(
        _ pan: SpaceSwipe.Pan, in order: [SpaceID], reduceMotion: Bool, chose: (SpaceID) -> Void = { _ in },
        landed: @escaping () -> Void = {}
    ) {
        // Another switch took the track over: the rest of the gesture must not stop its slide.
        if case .start = pan {} else if !state.isPanning { return }
        switch pan {
        case .start(let dx):
            state.pan(by: dx, width: width, start: onScreen, in: order)
            follow()
        case .move(let dx):
            state.pan(by: dx, width: width, start: nil, in: order)
            follow()
        case .end(let dx, let velocity):
            let target = state.endPan(by: dx, velocity: velocity, width: width, in: order)
            let left = state.position - onScreen
            if left == 0, let target { chose(target) }
            slide(Motion.settle(velocity: left == 0 || width == 0 ? 0 : -velocity / width / left, reduceMotion: reduceMotion), landed)
            if left != 0, let target { chose(target) }
        case .cancel:
            state.cancelPan()
            slide(Motion.settle(velocity: 0, reduceMotion: reduceMotion), landed)
        }
    }

    /// Something is on its way, or fingers hold it.
    private var isMoving: Bool { state.pages.count { $0.slot != nil } > 1 }

    /// Builds the lists near the shown one, one per pause, until something moves. One without its rows yet stays in place:
    /// a late frame may take longer than a pause, and parked it would never make them (#1614).
    private func prepare() {
        preparing?.cancel()
        preparing = Task { [weak self, clock] in
            var waits = 0
            while true {
                do { try await clock.sleep(for: Self.pause) } catch { return }
                guard let self, !Task.isCancelled else { return }
                if let fresh, waits < Self.maxWaits, !isBuilt(fresh.id) {
                    waits += 1
                    continue
                }
                waits = 0
                fresh = nil
                guard state.prepare() else { return }
                pages = state.pages
                fresh = pages.last
            }
        }
    }

    fileprivate func isFresh(_ space: SpaceID?) -> Bool { fresh.map { $0.id == space } ?? false }

    private func stopPreparing() {
        preparing?.cancel()
        if fresh != nil { fresh = nil }
    }

    /// There at once: under the fingers, or without a way to travel.
    private func follow() {
        stopPreparing()
        latestSlide += 1
        if pages != state.pages { pages = state.pages }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { position = state.position }
    }

    private func slide(_ animation: Animation, _ landed: @escaping () -> Void = {}) {
        stopPreparing()
        latestSlide += 1
        let current = latestSlide
        if pages != state.pages { pages = state.pages }
        // Not `.removed`: a spring's last point takes as long as the rest.
        withAnimation(animation, completionCriteria: .logicallyComplete) {
            position = state.position
        } completion: { [weak self] in
            guard let self, current == latestSlide else { return }
            state.settle()
            if pages != state.pages { pages = state.pages }
            prepare()
            landed()
            landings += 1
        }
    }
}

/// The track under the view: its offset, animated. Reduce Motion: it stays, and the pages fade by how far it would be.
private struct SpaceTrack: ViewModifier, Animatable {
    var position: CGFloat
    let model: SpacePagerModel
    let fades: Bool

    nonisolated var animatableData: CGFloat {
        get { position }
        set { position = newValue }
    }

    func body(content: Content) -> some View {
        // Unobserved: where a swipe that begins now takes over.
        // swiftlint:disable:next redundant_discardable_let
        let _ = model.onScreen = position
        content
            .environment(\.spaceTrackPosition, fades ? position : 0)
            .offset(x: fades ? 0 : -position * model.width)
    }
}

/// A page on its slot of the track.
public struct SpacePagePlace: ViewModifier {
    let model: SpacePagerModel
    let id: SpaceID?
    /// Nil: parked.
    let slot: Int?
    let fades: Bool
    @Environment(\.spaceTrackPosition) private var position

    /// Outside any window: beside the sidebar a parked List would lie over the workspace and take its drops.
    public static let parked: CGFloat = -100_000

    public func body(content: Content) -> some View {
        content
            .offset(x: x)
            .opacity(opacity)
    }

    private var x: CGFloat {
        guard let slot else { return model.isFresh(id) ? (fades ? 0 : model.position * model.width) : Self.parked }
        return fades ? 0 : CGFloat(slot) * model.width
    }

    private var opacity: Double {
        guard let slot else { return 0 }
        return fades ? max(0, 1 - abs(CGFloat(slot) - position)) : 1
    }
}

extension EnvironmentValues {
    /// The space whose list a sidebar row is in: during a swipe two lists are there.
    @Entry public var sidebarPage: SpaceID?
    @Entry fileprivate var spaceTrackPosition: CGFloat = 0
}
