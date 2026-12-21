import CoreGraphics
import Foundation

/// What `TranscriptHostCore` needs of the view showing its items (#983): the host's scroll view and row views (macOS:
/// `TranscriptTableCoordinator` over its `NSTableView`; iOS: #984). Indices are the core's item indices
/// (`TranscriptItem`: Load earlier, the rows, the bottom spacer); the view adds what it shows above them (the Mac table's
/// top spacer row). Offsets run top-down (0 = the content's top).
@MainActor protocol TranscriptViewport: AnyObject {
    // MARK: Reads

    /// Whether a view shows the items (before it is made, or after it went: every change is a no-op).
    var hasView: Bool { get }
    /// The viewport's top in the content (the scroll offset).
    var visibleTop: Double { get }
    /// The content's height (the document), bottom padding included.
    var contentHeight: Double { get }
    var viewportHeight: Double { get }
    /// The width rows lay out in (0: not sized yet): the one the view's last width pass sized its rows at, so a width
    /// change takes effect in its pass, never before (#1241: else rows answer the new column's layouts in rows the view
    /// holds at the old heights).
    var viewportWidth: Double { get }
    /// In a window: frames are coming (a slide runs, an animation shows).
    var isInWindow: Bool { get }
    var isInLiveResize: Bool { get }
    /// Item `index`'s top and height as the view holds them now (its rect; a height noted is its new one at once).
    func top(ofItem index: Int) -> Double
    func shownHeight(ofItem index: Int) -> Double
    /// What lies at offset `y`.
    func hit(atOffset y: Double) -> TranscriptViewportHit
    /// Items in view.
    func itemsInView() -> Range<Int>
    /// The hosted row's height (#939: the card's own); the Load earlier row's.
    func hostedHeight(_ pending: PendingQuestion) -> Double
    var loadEarlierHeight: Double { get }

    // MARK: Changes

    /// Scrolls the viewport's top to `offset` (the core checks and counts it).
    func setOffset(_ offset: Double)
    /// The items changed as `diff` says (the core's store already holds them), shown as `mode` says. `fading` (#186):
    /// the removed items (old indices, within `diff.removed`) that fade out over `Motion.toggleDuration`; the rest of
    /// the change is instant.
    func apply(_ diff: TranscriptItemDiff, mode: TranscriptCommitMode, fading: IndexSet)
    /// A turn fold is about to open or close (#1508): keeps a picture of what is in view under `top`. Ends one under way.
    func beginFoldSlide(top: Double)
    /// The rows changed and are in their places: plays the change from that picture (`TranscriptFoldSlide`).
    func runFoldSlide(top: Double, growth: Double, duration: Double)
    /// The rows themselves show again at once.
    func endFoldSlide()
    /// `items` (and the view's top inset, `includingTop`) changed height; over `duration` (0: at once), `completion`
    /// when the animation ends. The view's geometry is the new one at once.
    func noteHeights(ofItems items: IndexSet, includingTop: Bool, duration: Double, completion: (@MainActor () -> Void)?)
    /// The content's size follows its items' (after heights change, before scrolling against it).
    func fitDocument()
    /// Shown items take their current kind (`TranscriptHostCore.kind(ofItem:)`): nil = every shown item; `turning` =
    /// an expansion just changed (its chevron animates).
    func refreshCells(_ items: IndexSet?, turning: Bool)
    /// Runs `work` after the current run-loop turn (also inside a nested run of the loop, and while scrolling).
    func perform(nextTurn work: @escaping @MainActor () -> Void)
    /// Starts or stops calling `TranscriptHostCore.stepFollow()` once per frame (#233: the follow slide).
    func startFollowFrames()
    func stopFollowFrames()

    // MARK: Hooks

    /// The core moved the items' geometry (`event`: what did it), for diagnosis (#944).
    func noteGeometryChange(_ event: String)
    /// Heights changed, `animating` or at once; an animated one ended (`sameAgent`: begun for the agent shown now).
    func heightsChanged(animating: Bool)
    func heightAnimationEnded(sameAgent: Bool)
    /// The position or the pin may have changed (the bottom fade, #949).
    func positionChanged()
    /// Rows other than `ids` are gone: what the view keeps of them goes (the text selection).
    func pruned(keeping ids: Set<String>)
    /// The jump flash (#871, timed by the core's `highlight(rowID:)`): a tint over row `id`, kept over it as rows move
    /// until removed; fading out over `duration` seconds (never under Reduce Motion); gone.
    func showHighlight(rowID: String)
    func fadeHighlight(over duration: Double)
    func removeHighlight()
}

/// What lies at an offset of the viewport.
enum TranscriptViewportHit: Equatable {
    /// Above every item (the view's top inset).
    case above
    case item(Int)
    /// Past every item, or no view.
    case none
}

/// How a view shows a change of its items.
enum TranscriptCommitMode: Equatable {
    /// Row by row: removed, inserted, reloaded in place (drawn rows keep their last layout until the new one lands).
    case incremental
    /// Every row view made anew.
    case reload
    /// The views kept, retaking the items now at their indices (#816, #991: never insert above a shown row).
    case renumber
}
