import AppKit
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Scrolling the transcript (#629): measuring is time-boxed per scroll tick and continues at idle, and no finished
/// reply is parsed on the main thread while scrolling; an unparsed reply keeps its estimate until its parse lands.
@MainActor @Suite(.serialized, .timeLimit(.minutes(1))) struct TranscriptScrollMeasureTests {
    /// A window around a coordinator with its own parses and a manual clock.
    @MainActor final class Bench {
        let parses = MarkdownParses(cache: MarkdownBlockCache(countLimit: 5000))
        let clock = ManualClock()
        let coordinator: TranscriptTableCoordinator
        let scrollView: NSScrollView
        let window: NSWindow
        private(set) var rows: [TranscriptRow]

        /// `sizedAfterRows`: the rows arrive while the table has no width (its first fill waits for one).
        init(_ rows: [TranscriptRow], holdingParses: Bool = false, sizedAfterRows: Bool = false) async {
            self.rows = rows
            // Every row hosted: these pin the hosted path's parses and measuring (#629), which every reply took until
            // replies were drawn (ADR 0014, #737) and a row still takes until its layout lands.
            coordinator = TranscriptTableCoordinator(parses: parses, clock: clock,
                                                     layoutStore: TranscriptLayoutStore { _, _, _, _ in nil })
            scrollView = coordinator.makeScrollView()
            window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 764, height: 502), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            parses.holdsParses = holdingParses
            if sizedAfterRows { update(rows) }
            window.contentView = scrollView
            window.orderFrontRegardless()
            if !sizedAfterRows { update(rows) }
            await settle()
        }

        isolated deinit {
            coordinator.dismantle()
            window.close()
        }

        var table: NSTableView { scrollView.documentView as! NSTableView }  // swiftlint:disable:this force_cast
        var clip: NSClipView { scrollView.contentView }

        func update(_ rows: [TranscriptRow]) {
            self.rows = rows
            coordinator.update(TranscriptTableCoordinator.Input(
                rows: TranscriptRows(rows), isTurnActive: false, retry: nil, showsLoadEarlier: false, isLoadingOlder: false,
                loadOlder: nil, followRequest: 0, jumpRequest: 0, openTask: nil, taskKeys: [:],
                messageActionContext: MessageActionContext(), providerInfo: nil, linkPreviewer: nil, transcriptAttachments: nil,
                transcriptFiles: nil
            ))
        }

        func settle() async {
            for _ in 0 ..< 10 {
                scrollView.layoutSubtreeIfNeeded()
                await runMainLoop(for: 0.02)
            }
        }

        /// Moves the clip view as the person's scrolling does (the bounds change is not the table's own).
        func scroll(to y: Double) {
            clip.scroll(to: NSPoint(x: 0, y: max(0, y)))
            scrollView.reflectScrolledClipView(clip)
        }

        func isMeasured(_ id: String) -> Bool {
            guard let row = coordinator.tableRow(forID: id) else { return false }
            return coordinator.cache.height(forID: id, version: coordinator.versions[row - 1], width: Double(clip.bounds.width)) != nil
        }

        /// The item ids of the table rows within `viewports` viewports above the viewport's top (not in view).
        func idsAbove(viewports: ClosedRange<Double>) -> [String] {
            let height = Double(clip.bounds.height)
            let top = Double(clip.bounds.minY)
            let rect = NSRect(x: 0, y: top - height * viewports.upperBound, width: clip.bounds.width,
                              height: height * (viewports.upperBound - viewports.lowerBound))
            let range = table.rows(in: rect)
            return (range.lowerBound ..< range.upperBound).compactMap { row in
                guard row > 0, row <= coordinator.items.count, case .row(let item) = coordinator.items[row - 1] else { return nil }
                return item.id
            }
        }

        func idsInView() -> [String] {
            let range = table.rows(in: clip.bounds)
            return (range.lowerBound ..< range.upperBound).compactMap { row in
                guard row > 0, row <= coordinator.items.count, case .row(let item) = coordinator.items[row - 1] else { return nil }
                return item.id
            }
        }
    }

    /// Replies of a few paragraphs, a list and a code block each; `tag` makes their text unique to a test.
    static func replies(_ count: Int, tag: String = UUID().uuidString) -> [TranscriptRow] {
        (0 ..< count).map { index in
            let text = "## Reply \(index) \(tag)\n\nA paragraph that is long enough to wrap at least once in the transcript's column, "
                + "with **bold** and `code` in it.\n\n- one\n- two\n\n```swift\nlet value\(index) = \(index)\n```\n"
            return .text(id: "r\(index)", text: text, isStreaming: false)
        }
    }

    // MARK: Main-thread parses

    /// Rows lay out (and parse) off main before they show (ADR 0014): opening parses nothing on main. A reply the layout
    /// core leaves to its hosted cell waits for its parse (the app's builder parses into the same shared cache, so there
    /// it is a hit); released, the rows it opened to get their heights.
    @Test(arguments: [false, true]) func openingParsesNothingOnMain(sizedAfterRows: Bool) async {
        let bench = await Bench(Self.replies(120), holdingParses: true, sizedAfterRows: sizedAfterRows)
        #expect(Double(bench.clip.bounds.width) > 0)
        let shown = bench.idsInView()
        #expect(!shown.isEmpty)
        #expect(bench.parses.cache.mainThreadParses == 0)
        bench.parses.holdsParses = false
        #expect(await HostFixtures.eventually { bench.idsInView().allSatisfy(bench.isMeasured) },
                "a row the transcript opened to was not measured")
        #expect(bench.parses.cache.mainThreadParses == 0)
    }

    @Test func scrollingNeverParsesOnTheMainThread() async {
        let bench = await Bench(Self.replies(120), holdingParses: true)
        let atOpen = bench.parses.cache.mainThreadParses
        for _ in 0 ..< 40 where bench.clip.bounds.minY > 0 {
            await TranscriptTableBehaviourTests.wheel(bench.scrollView, by: 2000)
            await bench.settle()
        }
        #expect(bench.clip.bounds.minY < 0.5, "the wheel did not reach the top")
        #expect(bench.parses.cache.mainThreadParses == atOpen)
        // Released, every row near the viewport gets its parse and its height.
        bench.parses.holdsParses = false
        #expect(await HostFixtures.eventually { bench.idsInView().allSatisfy(bench.isMeasured) })
        #expect(bench.parses.cache.mainThreadParses == atOpen)
    }

    @Test func anUnparsedRowKeepsItsEstimateUntilItsParseLands() async throws {
        let bench = await Bench(Self.replies(120), holdingParses: true)
        bench.scroll(to: Double(bench.clip.bounds.minY) - 3000)
        await bench.settle()
        let id = try #require(bench.idsInView().first { !bench.isMeasured($0) })
        let row = try #require(bench.coordinator.tableRow(forID: id))
        let item = bench.coordinator.items[row - 1]
        let estimate = RowHeightEstimator.height(for: item, width: Double(bench.clip.bounds.width))
        #expect(abs(Double(bench.table.rect(ofRow: row).height) - estimate) < 0.5, "the skeleton's row moved before its parse")
        #expect(bench.coordinator.markdown.awaiting.contains(id))
        bench.parses.holdsParses = false
        #expect(await HostFixtures.eventually { bench.isMeasured(id) })
        #expect(!bench.coordinator.markdown.awaiting.contains(id))
    }

    @Test func aRowRemovedWhileItsParseIsPendingLeavesNothingBehind() async throws {
        let bench = await Bench(Self.replies(120), holdingParses: true)
        bench.scroll(to: Double(bench.clip.bounds.minY) - 3000)
        await bench.settle()
        let id = try #require(bench.idsInView().first { bench.coordinator.markdown.awaiting.contains($0) })
        bench.update(bench.rows.filter { $0.id != id })
        #expect(!bench.coordinator.markdown.awaiting.contains(id))
        bench.parses.holdsParses = false
        #expect(await HostFixtures.eventually { bench.parses.inFlight == 0 })
        await bench.settle()
        #expect(bench.coordinator.tableRow(forID: id) == nil)
    }

    // MARK: Budget

    @Test func aScrollTickMeasuresWithinItsBudgetAndIdleMeasuresTheRest() async throws {
        let bench = await Bench(Self.replies(200))
        #expect(await HostFixtures.eventually { bench.parses.landed > 0 && bench.parses.inFlight == 0 })
        // Each measurement takes 3 ms on the bench's clock: a 4 ms tick fits two.
        bench.coordinator.onMeasure = { [clock = bench.clock] in clock.advance(by: .milliseconds(3)) }
        bench.coordinator.counters = .init()
        bench.scroll(to: Double(bench.clip.bounds.minY) - 6000)
        #expect(bench.coordinator.counters.measurements == 2)
        #expect(bench.coordinator.pacing.isScrolling)
        // Each later pass measures within its own budget too; rows past it get the next pass, not the idle one.
        #expect(await HostFixtures.eventually { bench.idsInView().allSatisfy(bench.isMeasured) },
                "the rows in view were left at their estimates")
        #expect(bench.coordinator.pacing.idlePasses == 0)
        bench.coordinator.onMeasure = nil
        await bench.settle()
        let further = bench.idsAbove(viewports: 1.5 ... 2.5)
        #expect(!further.isEmpty)
        #expect(!further.allSatisfy(bench.isMeasured), "rows two viewports out were measured before idle")
        #expect(bench.coordinator.pacing.idlePasses == 0)
        await bench.clock.waitForSleepers(1)
        bench.clock.advance(by: TranscriptMeasurePacing.idleDelay)
        #expect(await HostFixtures.eventually { !bench.coordinator.pacing.isScrolling })
        #expect(bench.coordinator.pacing.idlePasses == 1)
        #expect(bench.idsAbove(viewports: 1.5 ... 2.5).allSatisfy(bench.isMeasured), "idle left rows two viewports out unmeasured")
        #expect(!bench.idsAbove(viewports: 4.5 ... 5.5).allSatisfy(bench.isMeasured), "idle reached past its reach")
    }
}
