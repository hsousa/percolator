import CoreGraphics
import CoreText
import Foundation

/// What the activity row's words slot (#654) draws now, for both cells: the turn's word (`TurnActivityWords`) at the
/// slot's size in `wordColour`, then from `TurnActivityRules.elapsedThreshold` on the turn's time (monospaced digits,
/// `timeColour`) a `Spacing.s` after it, all within `width` (the slot's, to the row's end): the time goes when both
/// don't fit, the word is cut at its end when it alone doesn't. Positions are from the slot's x on its baseline.
struct ActivityWordsLine {
    struct Run {
        let line: CTLine
        let x: Double
        let text: String
    }

    let word: String
    let runs: [Run]

    init(_ slot: ActivityWordsSlot, width: Double, now: Date, wordColour: CGColor, timeColour: CGColor) {
        let font = TranscriptFonts.system(size: slot.fontSize)
        word = TurnActivityWords.word(since: slot.start, now: now)
        var wordLine = Self.line(word, font: font, colour: wordColour)
        let wordWidth = CTLineGetTypographicBounds(wordLine, nil, nil, nil)
        if wordWidth > width,
           let cut = CTLineCreateTruncatedLine(wordLine, max(width, 0), .end, Self.line("…", font: font, colour: wordColour)) {
            wordLine = cut
        }
        var runs = [Run(line: wordLine, x: 0, text: word)]
        if let time = TurnActivityRules.elapsed(since: slot.start, now: now) {
            let timeLine = Self.line(time, font: TranscriptFonts.monospacedDigits(font), colour: timeColour)
            let x = wordWidth + Double(Spacing.s)
            if x + CTLineGetTypographicBounds(timeLine, nil, nil, nil) <= width {
                runs.append(Run(line: timeLine, x: x, text: time))
            }
        }
        self.runs = runs
    }

    /// Draws the runs with the slot's x and baseline at `origin`, in a context whose text matrix flips y
    /// (`scaleX: 1, y: -1`).
    func draw(_ slot: ActivityWordsSlot, at origin: CGPoint, in context: CGContext) {
        for run in runs {
            context.textPosition = CGPoint(x: origin.x + run.x, y: origin.y + slot.baseline)
            CTLineDraw(run.line, context)
        }
    }

    private static func line(_ text: String, font: CTFont, colour: CGColor) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
