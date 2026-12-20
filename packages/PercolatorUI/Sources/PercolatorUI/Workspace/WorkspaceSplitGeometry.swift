import Foundation

/// The widths the iOS workspace lays out against (#1263): the window's (the 900 pt threshold names devices: Duo and iPad
/// landscape, 13" portrait) and the workspace's own (the detail column: what the two panes share).
public struct WorkspaceWidth: Equatable, Sendable {
    /// At this window width and wider a split is the default and a reveal splits.
    public static let wideThreshold = 900.0

    public var window: Double
    public var workspace: Double

    public init(window: Double, workspace: Double) {
        self.window = window
        self.workspace = workspace
    }

    public var isWide: Bool { window >= Self.wideThreshold }
    /// Room for two minimum panes.
    public var fitsSplit: Bool { workspace >= WorkspaceSplitGeometry.minimumSplitWidth }
}

/// The split's divider (#1263): a 1 pt line in a 44 pt hit area, at least 280 pt per pane, halves by default (as the
/// Mac's side region); a drag near half snaps onto it (as the Mac's side divider, #820); a release (or fling) past a
/// pane's minimum closes the split, keeping the other pane. Pure, so the rules are tested.
public enum WorkspaceSplitGeometry {
    public static let minimumPane = 280.0
    public static let dividerHitWidth = 44.0
    public static let defaultRightFraction = 0.5
    /// The share a drag snaps onto, and how close (points) the divider must come to it.
    public static let snapFraction = 0.5
    public static let snapDistance = 12.0
    /// A VoiceOver increment or decrement.
    public static let accessibilityStep = 0.1

    public static var minimumSplitWidth: Double { 2 * minimumPane }

    /// `fraction` (the right half's share) kept within both panes' minimum; a non-finite one is the default. Without
    /// room for two minimum panes, halves.
    public static func clamped(_ fraction: Double, width: Double) -> Double {
        guard width >= minimumSplitWidth else { return 0.5 }
        let value = fraction.isFinite ? fraction : defaultRightFraction
        let low = minimumPane / width
        return min(max(value, low), 1 - low)
    }

    /// The right half's width in points at `fraction`.
    public static func rightWidth(_ fraction: Double, width: Double) -> Double {
        (clamped(fraction, width: width) * width).rounded()
    }

    /// The share while dragging: the divider follows the finger (rightward shrinks the right half), clamped; within
    /// `snapDistance` of half it sits on half.
    public static func live(from fraction: Double, translation: Double, width: Double) -> Double {
        guard width > 0 else { return clamped(fraction, width: width) }
        let right = rightWidth(fraction, width: width) - translation
        // Compared in points, before dividing: exactly `snapDistance` away snaps.
        if abs(right - snapFraction * width) <= snapDistance { return clamped(snapFraction, width: width) }
        return clamped(right / width, width: width)
    }

    /// The divider sits on the snap point (the view taps a haptic on the way in).
    public static func isSnapped(_ fraction: Double) -> Bool { fraction == snapFraction }

    public enum DragEnd: Equatable, Sendable {
        case resize(Double)
        /// The split closes; `keeping` shows alone.
        case close(keeping: SplitSide)
    }

    /// A drag's release: where the fling would land (`predicted`) past a pane's minimum closes the split keeping the
    /// other pane; otherwise the divider stays where the finger left it (`translation`), clamped.
    public static func dragEnd(from fraction: Double, translation: Double, predicted: Double, width: Double) -> DragEnd {
        let start = rightWidth(fraction, width: width)
        let landing = start - predicted
        if landing < minimumPane { return .close(keeping: .left) }
        if width - landing < minimumPane { return .close(keeping: .right) }
        return .resize(live(from: fraction, translation: translation, width: width))
    }

    /// A split half's title menu's room in the nav bar (#1263): the half's width less its controls and the gap before
    /// them (none without controls), never negative. The title truncates within it rather than run into the other half.
    public static func titleWidth(half: Double, controls: Double, gap: Double) -> Double {
        max(0, half - (controls > 0 ? controls + gap : 0))
    }

    /// The title room under which a split's right half gives up ◫ (#1284): Show Alone in either half's title menu also
    /// ends the split.
    public static let minimumTitleBesideToggle = 120.0

    /// ◫ ends the right half while its title keeps `minimumTitleBesideToggle` beside the half's controls and ◫ (an open
    /// Duo's right half, short of the status bar, drops it). `toggle` counts its spacing from the controls; unmeasured
    /// (`half` 0) keeps it: the split's way out shows.
    public static func showsSplitToggle(half: Double, controls: Double, toggle: Double, gap: Double) -> Bool {
        guard half > 0 else { return true }
        return titleWidth(half: half, controls: controls + toggle, gap: gap) >= minimumTitleBesideToggle
    }

    /// Where a split's right half of the nav bar ends (window points): the right pane's edge, or sooner where the window
    /// keeps a top bar's content clear of its trailing edge (an open Duo's status bar sits at the bar's top trailing
    /// corner). `barMaxX` = where the bar's content must stop, in window points; 0 = not known.
    public static func rightHalfEnd(paneMaxX: Double, barMaxX: Double) -> Double {
        guard barMaxX > 0 else { return paneMaxX }
        return min(paneMaxX, barMaxX)
    }

    /// The one pane's title menu sits centred in its bar (#1284): the system moves the principal item leading when the
    /// trailing controls leave no room (a folded Duo's simulator), and its two lines then align leading as a split
    /// half's do. Within a point of the bar's centre (rounding), else leading.
    public static func titleIsCentered(midX: Double, barMidX: Double) -> Bool {
        abs(midX - barMidX) <= 1
    }

    /// A VoiceOver step: increment grows the right half.
    public static func adjusted(_ fraction: Double, increment: Bool, width: Double) -> Double {
        clamped(clamped(fraction, width: width) + (increment ? accessibilityStep : -accessibilityStep), width: width)
    }

    /// The divider's accessibility value: the right half's share in whole percent.
    public static func percent(_ fraction: Double, width: Double) -> Int {
        Int((clamped(fraction, width: width) * 100).rounded())
    }
}
