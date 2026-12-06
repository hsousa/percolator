#if os(macOS)
import AppKit
import CoreText

/// The activity row's word and time on the Mac (#654): the cell's own view over the words slot, so a new word's
/// crossfade is this layer's alone and the bubbles beside it keep rising. Draws `ActivityWordsLine` as of `now`. The
/// iOS cell draws the same line on its canvas (a sibling of the bubbles there).
final class ActivityWordsNSView: NSView {
    var slot: ActivityWordsSlot? {
        didSet {
            // Another turn's row: what was drawn says nothing about it.
            if slot?.start != oldValue?.start { drawnWord = nil }
            if slot != oldValue { needsDisplay = true }
        }
    }
    var now: () -> Date = Date.init
    var reduceMotion = false
    /// The word drawn last: a new one crossfades in.
    private(set) var drawnWord: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    /// The second's tick: a new word crossfades in (`TurnActivityWords.crossfades`), then the view redraws.
    func tick() {
        guard let slot else { return }
        if TurnActivityWords.crossfades(from: drawnWord, to: TurnActivityWords.word(since: slot.start, now: now()),
                                        reduceMotion: reduceMotion) {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = TurnActivityWords.fade
            layer?.add(fade, forKey: kCATransition)
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let slot, let context = NSGraphicsContext.current?.cgContext else { return }
        let palette = TranscriptPalette.appKit()
        let line = ActivityWordsLine(slot, width: Double(bounds.width), now: now(), wordColour: palette(.brand),
                                     timeColour: palette(.tint(.tertiary)))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        line.draw(slot, at: .zero, in: context)
        drawnWord = line.word
    }

    /// Decorative: clicks, hovers and selection belong to the row under it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
#endif
