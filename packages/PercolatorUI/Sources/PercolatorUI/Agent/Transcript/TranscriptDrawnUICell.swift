#if os(iOS)
import CoreText
import PercolatorProtocol
import SwiftUI
import UIKit

/// The UIKit twin of `TranscriptDrawnCell` (#984, ADR 0014): a collection view cell drawing a finished `RowLayout`
/// through `TranscriptRowPainter` in `draw(_:)`, with the native views the layout reserves placed per the shared
/// `TranscriptCellPlacement`, made on first need. A tap on a toggle toggles it (`TranscriptRowState`); on a picture or
/// a loaded file image it opens the viewer; on a link it opens it (#985, `TranscriptRowLinks`; the long-press menu is
/// the coordinator's). Text motion (#987, `+Motion`): streamed chunks fade or sweep in, a sent prompt springs in, a
/// queued one fades in, all decided as the Mac cell's (`StreamingReveal.landing`). Selection is #643 G.
final class TranscriptDrawnUICell: UICollectionViewCell {
    static let reuseIdentifier = "transcript-drawn-cell"

    private(set) var rowLayout: RowLayout?
    private(set) var expansion: Expansion = [:]
    var isExpanded: Bool { rowLayout?.isExpanded(in: expansion) ?? false }

    /// Thumbnails of file images come from here; nil: images are unavailable.
    var files: TranscriptFiles? {
        didSet {
            guard files !== oldValue else { return }
            dropThumbnails()
            if let rowLayout { loadThumbnails(rowLayout) }
            canvas.setNeedsDisplay()
            updateAccessibilityElements()
        }
    }
    /// A tap on a toggle: its `TranscriptRowState` key and default.
    var onToggle: ((String, Bool) -> Void)?
    /// A tap on a link (#985): the host's `LinkOpener`; nil leaves links inert.
    var openLink: ((URL) -> Void)?
    var openTask: ((String) -> Void)?
    var openLanding: ((LandingSummary) -> Void)?
    /// Archive Session on the row it names; nil: on none.
    var archiveLanding: LandingArchive?
    var openDiff: ((String) -> Void)?
    /// Fetches a call's left-out output again (#1704); nil: no Retry on such a step.
    var loadOutput: ((String) -> Void)?
    var taskKeys: [String: String] = [:]
    /// The commands a prompt tints (`TranscriptCollectionCoordinator.Input.commands`).
    var commands = KnownCommands() {
        didSet { if commands != oldValue { canvas.setNeedsDisplay() } }
    }
    var retry: (() -> Void)?
    var attachments: TranscriptAttachments?
    /// Reduce Motion (the host's): no fade-in, a still spinner, streamed text at once.
    var reduceMotion = false {
        didSet { if reduceMotion { stopReveal() } }
    }
    /// Streamed chunks fade in (#233; off with `\.textMotion`, `-UITesting`, and for a catch-up's rows).
    var revealsStreaming = true {
        didSet { if !revealsStreaming { stopReveal() } }
    }
    /// The streamed text's fade, and when it is now (`revealClock`).
    var reveal = StreamingReveal()
    var revealClock: any Clock<Duration> = ContinuousClock() {
        didSet { revealNow = MotionTime.elapsed(on: revealClock) }
    }
    lazy var revealNow: () -> Duration = MotionTime.elapsed(on: revealClock)
    /// Redraws the fading band each frame while one fades.
    var revealLink: CADisplayLink?
    /// The next row shown entered live (`TranscriptHostCore.shows`): a tall reply sweeps in, a sent prompt springs in.
    /// Spent by that show.
    var entersLive = false
    /// Asked once per row the cell starts showing that fades in (`RowLayout.fadesIn`): true = its first appearance
    /// (`TranscriptRowState.markEntered`).
    var onEnter: ((String) -> Bool)?
    /// The shown row fades in, or springs in, once the cell is in a window.
    var pendingFade = false
    var pendingSpring = false
    var pasteboard: MessagePasteboard = .system
    /// Now, for the activity row's ticking time (tests set it).
    var now: () -> Date = Date.init
    /// The host's `agentEpoch` when this cell last took a row: a cell from before a retarget forgets its row first.
    var agentEpoch = 0

    /// Draws the row (a subview, so the native views sit above it), sized by `drawing`, never with an animating cell.
    let canvas = Canvas()
    private var drawing = TranscriptCellDrawing()
    /// Handed out again: what it last showed is nothing to collapse from.
    private var isReused = false
    /// The state drawn now: the row's, or during a collapse the state before it.
    var shownExpansion: Expansion { drawing.shown(expansion) }
    private(set) var retryButton: UIButton?
    private(set) var spinners: [GlyphSpinnerUIView] = []
    /// The activity row's rising bubbles (#654): one view per slot (a row has at most one), made on first need.
    private(set) var bubbleMarks: [BubbleMarkUIView] = []
    /// The word the activity row drew last (#654): a new one crossfades in.
    private(set) var drawnActivityWord: String?
    private(set) var progressBars: [CompactionBarUIView] = []
    private(set) var openTaskButton: UIButton?
    private(set) var landingButton: UIButton?
    private(set) var archiveButton: UIButton?
    private var landing: LandingSummary?
    private var openTaskKey: String?
    private(set) var openDiffButtons: [UIButton] = []
    private var openDiffPaths: [String] = []
    private(set) var loadOutputButtons: [UIButton] = []
    private var loadOutputTools: [String] = []
    private(set) var clipViews: [TranscriptClipUIView] = []
    private(set) var copyButtons: [TranscriptCopyCodeUIButton] = []
    private(set) var chevrons: [UIImageView] = []
    private var attachmentHost: UIHostingController<AnyView>?
    /// What the tiles' root was built from: rebuilt when any of them changes.
    private var attachmentRoot: (slot: AttachmentRowSlot, rowID: String, source: TranscriptAttachments?)?
    private var elapsedTimer: Timer?
    private var thumbnails: [String: TranscriptThumbnail] = [:]
    private var thumbnailLoads: [String: Task<Void, Never>] = [:]
    /// The accessibility elements of the shown row's regions (#741's, read by UI tests; full parity is #643 E).
    private var regionElements: [RegionElement] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.clipsToBounds = true
        canvas.cell = self
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.contentMode = .redraw
        contentView.addSubview(canvas)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (cell: Self, _) in
            cell.canvas.setNeedsDisplay()
            cell.placeSubviews()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    isolated deinit {
        thumbnailLoads.values.forEach { $0.cancel() }
        elapsedTimer?.invalidate()
        revealLink?.invalidate()
    }

    /// Shows `layout` in `expansion` (a key absent: its default). Another row drops the last one's thumbnails and flashes.
    func show(_ layout: RowLayout, expansion: Expansion) {
        let expansion = layout.expansion { key, defaultValue in expansion[key] ?? defaultValue }
        let replaced = isReused ? nil : rowLayout.map { (id: $0.id, expansion: self.expansion) }
        isReused = false
        guard layout.id != rowLayout?.id || layout.version != rowLayout?.version || layout.context != rowLayout?.context
            || expansion != self.expansion else {
            // The same row: the surface's actions (Retry, Open in Tasks/Diff) may have changed since `configure`, and a
            // reuse stopped the elapsed timer.
            placeSubviews()
            updateElapsedTimer()
            return
        }
        let newRow = layout.id != rowLayout?.id
        // Another turn's activity row (or none): the word drawn last says nothing about it.
        if Self.activityStart(layout) != rowLayout.flatMap(Self.activityStart) { drawnActivityWord = nil }
        if newRow {
            dropThumbnails()
            copyButtons.forEach { $0.resetFlash() }
        }
        let landing = revealLanding(of: layout, expansion: expansion, newRow: newRow)
        let springs = newRow && entersLive && layout.springsIn
        entersLive = false
        drawing.take(layout, expansion: expansion, replacing: replaced)
        rowLayout = layout
        self.expansion = expansion
        placeCanvas()
        placeSubviews()
        updateElapsedTimer()
        loadThumbnails(layout)
        if newRow {
            fadeInIfEntering(layout)
            springInIfEntering(springs)
        }
        landReveal(landing)
        canvas.setNeedsDisplay()
    }

    /// The host shows another agent: the next row shown is another row even under the same id.
    func forgetRow() {
        rowLayout = nil
        attachmentRoot = nil
        stopReveal()
        clipViews.forEach { $0.forgetRow() }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        drawing = TranscriptCellDrawing()
        isReused = true
        canvas.setNeedsDisplay()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let sliding = UIView.inheritedAnimationDuration > 0
        // The cell and its clip slide; what is in it is placed at once (#1115).
        UIView.performWithoutAnimation {
            if !sliding { settleDrawing() }
            placeCanvas()
            placeSubviews()
        }
    }

    /// The last height animation ended, or the cell was laid out outside one (`animating` nil: its layer says whether it
    /// still slides): a finished collapse draws its own state.
    func settleDrawing(animating: Bool? = nil) {
        guard let rowLayout else { return }
        let animating = animating ?? layer.animationKeys()?.contains { $0.hasPrefix("bounds") } ?? false
        guard drawing.settle(rowLayout, expansion: expansion, cellHeight: Double(bounds.height), animating: animating) else { return }
        placeCanvas()
        placeSubviews()
        updateElapsedTimer()
        canvas.setNeedsDisplay()
    }

    private func placeCanvas() {
        canvas.frame = rowLayout.map { drawing.canvas($0, expansion: expansion, cell: bounds.size) } ?? contentView.bounds
    }

    // MARK: Native views

    var placement: TranscriptCellPlacement {
        guard let rowLayout else { return TranscriptCellPlacement() }
        return TranscriptCellPlacement.make(rowLayout, expansion: shownExpansion, width: Double(bounds.width), actions: .init(
            retry: retry != nil, openTask: openTask != nil, openLanding: openLanding != nil,
            archivesLanding: archiveLanding?.row, taskKeys: taskKeys, openDiff: openDiff != nil,
            loadOutput: loadOutput != nil))
    }

    /// Places the native views the row's shown state reserves (hidden when it has none).
    func placeSubviews() {
        let placement = self.placement
        placeRetry(placement.retry)
        placeOpenTask(placement.openTask)
        placeLanding(placement.landing)
        placeArchive(placement.archive)
        placeOpenDiffs(placement.openDiffs)
        placeLoadOutputs(placement.loadOutputs)
        place(&spinners, at: placement.spinners, make: GlyphSpinnerUIView.init) { [traitCollection, reduceMotion] view in
            view.arc.update(color: UIColor.secondaryLabel.resolvedColor(with: traitCollection).cgColor, reduceMotion: reduceMotion)
        }
        place(&bubbleMarks, at: placement.bubbles, make: BubbleMarkUIView.init) { [traitCollection, reduceMotion] view in
            view.mark.update(color: TranscriptPalette.uiKit(traits: traitCollection)(.brand), reduceMotion: reduceMotion)
        }
        place(&progressBars, at: placement.bars, make: CompactionBarUIView.init) { [reduceMotion] in $0.update(reduceMotion: reduceMotion) }
        placeTiles(placement.tiles)
        placeClips(placement)
        placeCopies(placement.copies)
        placeChevrons(placement.chevrons)
        updateAccessibilityElements()
    }

    /// One view per rect (made on first need, the rest hidden).
    private func place<View: UIView>(_ views: inout [View], at rects: [CGRect], make: () -> View, configure: (View) -> Void = { _ in }) {
        while views.count < rects.count {
            let view = make()
            contentView.addSubview(view)
            views.append(view)
        }
        for (index, view) in views.enumerated() {
            view.isHidden = index >= rects.count
            guard index < rects.count else { continue }
            view.frame = rects[index]
            configure(view)
        }
    }

    private func placeRetry(_ rect: CGRect?) {
        guard let rect else {
            retryButton?.isHidden = true
            return
        }
        let button = retryButton ?? {
            var configuration = UIButton.Configuration.bordered()
            configuration.title = String(localized: "Retry", bundle: .module)
            configuration.buttonSize = .small
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.retry?() })
            button.accessibilityIdentifier = "agent-retry"
            contentView.addSubview(button)
            retryButton = button
            return button
        }()
        button.isHidden = false
        let size = button.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: rect.height))
        button.frame = CGRect(x: rect.maxX - size.width, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    private func placeOpenTask(_ placement: TranscriptCellPlacement.Keyed?) {
        guard let placement else {
            openTaskButton?.isHidden = true
            openTaskKey = nil
            return
        }
        let button = openTaskButton ?? {
            var configuration = UIButton.Configuration.plain()
            configuration.title = String(localized: "Open in Tasks", bundle: .module)
            configuration.contentInsets = .zero
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                if let key = self?.openTaskKey { self?.openTask?(key) }
            })
            button.titleLabel?.font = .preferredFont(forTextStyle: .caption1)
            button.accessibilityIdentifier = "open-in-tasks"
            contentView.addSubview(button)
            openTaskButton = button
            return button
        }()
        openTaskKey = placement.value
        button.isHidden = false
        let size = button.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: placement.rect.height))
        button.frame = CGRect(x: placement.rect.minX, y: placement.rect.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The merge queue card's Archive Session (#1632), trailing, a finger tall.
    private func placeArchive(_ placement: TranscriptCellPlacement.Archive?) {
        guard let placement else {
            archiveButton?.isHidden = true
            return
        }
        let button = archiveButton ?? {
            let button = UIButton(primaryAction: UIAction { [weak self] _ in self?.archiveLanding?.perform() })
            button.accessibilityIdentifier = "landing-archive"
            contentView.addSubview(button)
            archiveButton = button
            return button
        }()
        var configuration = placement.isProminent ? UIButton.Configuration.borderedProminent() : .bordered()
        configuration.title = String(localized: "Archive Session", bundle: .module)
        configuration.titleLineBreakMode = .byTruncatingTail
        button.configuration = configuration
        button.isHidden = false
        button.frame = placement.rect
    }

    /// The merge queue card's Details (#1607): as wide as the card, or beside Archive Session; a finger tall.
    private func placeLanding(_ placement: TranscriptCellPlacement.Landing?) {
        landing = placement?.summary
        guard let placement else {
            landingButton?.isHidden = true
            return
        }
        let button = landingButton ?? {
            var configuration = UIButton.Configuration.bordered()
            configuration.title = String(localized: "Details", bundle: .module)
            configuration.titleLineBreakMode = .byTruncatingTail
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
                if let landing = self?.landing { self?.openLanding?(landing) }
            })
            button.accessibilityIdentifier = "landing-details"
            contentView.addSubview(button)
            landingButton = button
            return button
        }()
        button.isHidden = false
        button.frame = placement.rect
    }

    private func placeLoadOutputs(_ loads: [TranscriptCellPlacement.Keyed]) {
        loadOutputTools = loads.map(\.value)
        place(&loadOutputButtons, at: loads.map(\.rect), make: { [unowned self] in
            var configuration = UIButton.Configuration.bordered()
            configuration.title = String(localized: "Retry", bundle: .module)
            configuration.buttonSize = .small
            configuration.contentInsets = .zero
            let button = UIButton(configuration: configuration)
            button.accessibilityIdentifier = "tool-output-retry"
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button, let index = self.loadOutputButtons.firstIndex(of: button),
                      self.loadOutputTools.indices.contains(index) else { return }
                self.loadOutput?(self.loadOutputTools[index])
            }, for: .primaryActionTriggered)
            return button
        })
    }

    private func placeOpenDiffs(_ opens: [TranscriptCellPlacement.Keyed]) {
        openDiffPaths = opens.map(\.value)
        place(&openDiffButtons, at: opens.map(\.rect), make: { [unowned self] in
            let title = String(localized: "Open in Diff Tab", bundle: .module)
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: "arrow.up.right.square"), for: .normal)
            button.tintColor = .secondaryLabel
            button.accessibilityLabel = title
            button.accessibilityIdentifier = "diff-block-open"
            button.addAction(UIAction { [weak self, weak button] _ in
                guard let self, let button, let index = self.openDiffButtons.firstIndex(of: button),
                      self.openDiffPaths.indices.contains(index) else { return }
                self.openDiff?(self.openDiffPaths[index])
            }, for: .primaryActionTriggered)
            return button
        })
    }

    /// A prompt's attachment tiles: the shared SwiftUI row (`PromptAttachmentRow`: thumbnails via
    /// `TranscriptAttachments.previews`, a tap previews where the host offers one), hosted only in the rows that have tiles.
    private func placeTiles(_ tiles: TranscriptCellPlacement.Tiles?) {
        guard let tiles, let rowLayout else {
            attachmentHost?.view.isHidden = true
            return
        }
        let host = attachmentHost ?? {
            let host = UIHostingController(rootView: AnyView(EmptyView()))
            host.sizingOptions = []
            host.view.backgroundColor = .clear
            contentView.addSubview(host.view)
            attachmentHost = host
            return host
        }()
        let built = attachmentRoot.map { $0.slot == tiles.slot && $0.rowID == rowLayout.id && $0.source === attachments } ?? false
        if !built {
            attachmentRoot = (tiles.slot, rowLayout.id, attachments)
            let attachments = tiles.slot.tiles.map(\.attachment)
            host.rootView = AnyView(
                PromptAttachmentRow(attachments: attachments, rowID: rowLayout.id)
                    .environment(\.transcriptAttachments, self.attachments)
                    .frame(maxWidth: .infinity, alignment: .trailing))
        }
        host.view.isHidden = false
        host.view.alpha = tiles.opacity
        host.view.frame = tiles.rect
    }

    private func placeClips(_ placement: TranscriptCellPlacement) {
        place(&clipViews, at: placement.clipRects, make: TranscriptClipUIView.init)
        guard let id = rowLayout?.id else { return }
        for (view, slot) in zip(clipViews, placement.clips) { view.show(slot, rowID: id) }
    }

    private func placeCopies(_ copies: [TranscriptCellPlacement.Keyed]) {
        place(&copyButtons, at: copies.map(\.rect), make: { [unowned self] in
            let button = TranscriptCopyCodeUIButton()
            button.onCopy = { [weak self] code in self?.pasteboard.setString(code) }
            return button
        })
        for (button, copy) in zip(copyButtons, copies) { button.code = copy.value }
        for button in copyButtons.dropFirst(copies.count) { button.resetFlash() }
    }

    /// Disclosure chevrons, pointing down while expanded (turns animate with #643 F).
    private func placeChevrons(_ placements: [TranscriptCellPlacement.Keyed]) {
        place(&chevrons, at: placements.map(\.rect), make: {
            let view = UIImageView()
            view.contentMode = .center
            view.tintColor = .secondaryLabel
            view.isAccessibilityElement = false
            return view
        })
        for (view, placement) in zip(chevrons, placements) {
            view.image = UIKitTranscriptSymbols.symbol("chevron.right", size: placement.rect.height, weight: .semibold)
            view.transform = .identity
            view.frame = placement.rect
            view.transform = isExpanded(placement.value) ? CGAffineTransform(rotationAngle: .pi / 2) : .identity
        }
    }

    func isExpanded(_ key: String) -> Bool {
        expansion[key] ?? rowLayout?.folds.first { $0.key == key }?.expandsByDefault ?? false
    }

    // MARK: Taps

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        tap(at: recognizer.location(in: contentView))
    }

    /// A tap at `point` (cell coordinates): a toggle toggles, a picture or loaded file image opens the viewer.
    @discardableResult
    func tap(at point: CGPoint) -> Bool {
        guard let rowLayout else { return false }
        let width = Double(bounds.width)
        let x = TranscriptRowPainter.contentX(width: width)
        if let files {
            let geometry = FoldGeometry(folds: rowLayout.folds, expansion: shownExpansion)
            for placed in rowLayout.pieces where TranscriptRowPainter.isShown(placed, in: rowLayout, expansion: shownExpansion) {
                for decoration in placed.layout.decorations {
                    let origin = CGPoint(x: x + placed.origin.x, y: geometry.y(placed.origin.y))
                    // The viewer zooms out of the picture as drawn (#479): its rect in window coordinates.
                    switch decoration {
                    case .picture(let slot) where slot.rect.offsetBy(dx: origin.x, dy: origin.y).contains(point):
                        let frame = contentView.convert(slot.rect.offsetBy(dx: origin.x, dy: origin.y), to: nil)
                        files.view(slot.source, siblings: slot.siblings, from: frame)
                        return true
                    case .image(let slot) where slot.rect.offsetBy(dx: origin.x, dy: origin.y).contains(point):
                        guard let path = slot.path, thumbnails[path]?.isImage == true else { continue }
                        files.view(.file(path), from: contentView.convert(slot.rect.offsetBy(dx: origin.x, dy: origin.y), to: nil))
                        return true
                    default: continue
                    }
                }
            }
        }
        if let toggle = TranscriptCellPlacement.toggle(at: point, in: rowLayout, expansion: shownExpansion, rowExpanded: isExpanded,
                                                       width: width) {
            onToggle?(toggle.key, toggle.defaultValue)
            return true
        }
        guard let openLink, let url = link(at: point) else { return false }
        openLink(url)
        return true
    }

    /// The link under `point` (cell coordinates) as drawn now, within a finger's reach: a shown clip's at its scroll, else
    /// the row's (#985).
    func link(at point: CGPoint) -> URL? {
        guard let rowLayout else { return nil }
        let clips = clipViews.filter { !$0.isHidden }.map {
            TranscriptRowLinks.Clip(frame: $0.frame, offset: $0.scrollOffset, links: $0.slot?.content.links ?? [])
        }
        let links = TranscriptRowLinks.shown(rowLayout, expansion: shownExpansion, width: Double(bounds.width))
        return TranscriptRowLinks.url(at: point, links: links, clips: clips, slop: TranscriptRowLinks.touchSlop)
    }

    // MARK: Elapsed time

    var elapsedSlot: (slot: ElapsedSlot, origin: CGPoint)? {
        guard let rowLayout else { return nil }
        for (shown, origin) in TranscriptCellPlacement.shownDecorations(rowLayout, expansion: shownExpansion) {
            if case .elapsed(let slot) = shown.decoration { return (slot, origin) }
        }
        return nil
    }

    /// The activity row's words slot (#654) and where it draws, if the row has one.
    var activityWordsSlot: TranscriptCellPlacement.Words? { placement.activityWords }

    /// The turn start of `layout`'s activity words, if it has them.
    private static func activityStart(_ layout: RowLayout) -> Date? {
        for case .activityWords(let slot) in layout.pieces.flatMap(\.layout.decorations) { return slot.start }
        return nil
    }

    /// When what ticks began: the compacting card's time or the activity row's turn (nil: nothing ticks).
    private var tickingStart: Date? { elapsedSlot?.slot.start ?? activityWordsSlot?.slot.start }

    /// Once a second from the turn's start while the row shows a ticking slot in a window; only the canvas redraws.
    private func updateElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        guard let start = tickingStart, window != nil else { return }
        let fraction = now().timeIntervalSince(start).truncatingRemainder(dividingBy: 1)
        let timer = Timer(fire: now().addingTimeInterval(1 - max(fraction, 0)), interval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickElapsed() }
        }
        RunLoop.main.add(timer, forMode: .common)
        elapsedTimer = timer
    }

    /// Redraws the canvas (the timer's tick); a new activity word crossfades in (a plain swap under Reduce Motion).
    func tickElapsed() {
        if let words = activityWordsSlot,
           TurnActivityWords.crossfades(from: drawnActivityWord, to: TurnActivityWords.word(since: words.slot.start, now: now()),
                                        reduceMotion: reduceMotion) {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = TurnActivityWords.fade
            canvas.layer.add(fade, forKey: kCATransition)
        }
        canvas.setNeedsDisplay()
    }

    var isTicking: Bool { elapsedTimer?.isValid == true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateElapsedTimer()
        startPendingFade()
        startPendingSpring()
        if window == nil { stopReveal() } else { updateRevealLink() }
    }

    // MARK: Thumbnails

    private func loadThumbnails(_ layout: RowLayout) {
        for case .image(let slot) in layout.pieces.flatMap(\.layout.decorations) {
            let key = slot.path ?? ""
            guard thumbnails[key] == nil else { continue }
            guard let path = slot.path, let files else {
                thumbnails[key] = .unavailable
                continue
            }
            if let cached = files.thumbnails.cached(.init(session: files.session, row: layout.id, path: path)) {
                thumbnails[key] = .image(cached)
                continue
            }
            thumbnails[key] = .loading
            let row = layout.id
            thumbnailLoads[key] = Task { [weak self] in
                let image = await files.thumbnail(row: row, path: path)
                guard let self, !Task.isCancelled, self.rowLayout?.id == row, self.files === files else { return }
                self.thumbnailLoads[key] = nil
                self.thumbnails[key] = image.map(TranscriptThumbnail.image) ?? .unavailable
                self.canvas.setNeedsDisplay()
                // The image's element appears once it is known (#479).
                self.updateAccessibilityElements()
            }
        }
    }

    private func dropThumbnails() {
        thumbnailLoads.values.forEach { $0.cancel() }
        thumbnailLoads.removeAll()
        thumbnails.removeAll()
    }

    // MARK: Drawing

    /// What the painter draws now.
    var paintedRow: TranscriptRowPainter.Row? {
        guard let rowLayout else { return nil }
        let thumbnails = self.thumbnails
        return TranscriptRowPainter.Row(layout: rowLayout, width: Double(bounds.width), expansion: shownExpansion,
                                        thumbnail: { thumbnails[$0 ?? ""] }, commands: commands)
    }

    fileprivate func draw(_ rect: CGRect, in context: CGContext) {
        guard let row = paintedRow else { return }
        TranscriptRowPainter.paint(row, dirty: rect, passes: reveal.passes(at: revealNow()),
                                   palette: .uiKit(traits: traitCollection), symbols: UIKitTranscriptSymbols(traits: traitCollection),
                                   in: context)
        drawElapsed(in: context)
        drawActivityWords(in: context)
    }

    /// The activity row's word and time in their slot (#654), as of now.
    private func drawActivityWords(in context: CGContext) {
        guard let words = activityWordsSlot else { return }
        let palette = TranscriptPalette.uiKit(traits: traitCollection)
        let line = ActivityWordsLine(words.slot, width: Double(words.rect.width), now: now(), wordColour: palette(.brand),
                                     timeColour: palette(.tint(.tertiary)))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        line.draw(words.slot, at: words.rect.origin, in: context)
        drawnActivityWord = line.word
    }

    /// The activity row's time in its slot (secondary, monospaced digits), as of now.
    private func drawElapsed(in context: CGContext) {
        guard let (slot, origin) = elapsedSlot, let text = TurnActivityRules.elapsed(since: slot.start, now: now()) else { return }
        let x = TranscriptRowPainter.contentX(width: Double(bounds.width))
        let font = UIFont.monospacedDigitSystemFont(ofSize: slot.fontSize, weight: .regular)
        let color = UIColor.secondaryLabel.resolvedColor(with: traitCollection)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        context.saveGState()
        defer { context.restoreGState() }
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let shift = slot.rightAligned ? CTLineGetTypographicBounds(line, nil, nil, nil) : 0
        context.textPosition = CGPoint(x: x + origin.x + slot.x - shift, y: origin.y + slot.baseline)
        CTLineDraw(line, context)
    }

    final class Canvas: UIView {
        weak var cell: TranscriptDrawnUICell?

        override func draw(_ rect: CGRect) {
            guard let context = UIGraphicsGetCurrentContext() else { return }
            cell?.draw(rect, in: context)
        }
    }

    // MARK: Accessibility

    /// The row's regions as elements (text read as static text, toggles as buttons with their state, pictures and loaded
    /// file images as buttons opening the viewer, #479), then its native views: what VoiceOver and UI tests reach. Links
    /// and the full Mac set are #643 E.
    private func updateAccessibilityElements() {
        // On the content view: a collection view cell's accessibility walks it, never the cell's own list.
        guard let rowLayout else {
            contentView.accessibilityElements = nil
            return
        }
        let x = TranscriptRowPainter.contentX(width: Double(bounds.width))
        let geometry = FoldGeometry(folds: rowLayout.folds, expansion: expansion)
        let regions = (rowLayout.regions.isEmpty ? rowLayout.textRegions() : rowLayout.regions).filter { region in
            guard !geometry.hides(top: region.rect.minY, bottom: region.rect.maxY), !region.expandedOnly || isExpanded else { return false }
            // A file image only once its thumbnail is known (none while it loads).
            if case .image(let slot) = region.kind { return InlineImageAccessibility(slot: slot, thumbnail: thumbnails[slot.path ?? ""]) != nil }
            return true
        }
        if regionElements.count != regions.count { regionElements = regions.map { _ in RegionElement(accessibilityContainer: contentView) } }
        for (element, region) in zip(regionElements, regions) {
            let key = region.key ?? rowLayout.expansionID
            let expanded = region.kind == .toggle ? isExpanded(key) : isExpanded
            element.cell = self
            element.toggleKey = region.kind == .toggle
                ? (key, rowLayout.folds.first { $0.key == key }?.expandsByDefault ?? false) : nil
            element.viewerSource = nil
            element.siblings = nil
            element.accessibilityIdentifier = region.id
            element.accessibilityFrameInContainerSpace = geometry.rect(region.rect(expanded: expanded)).offsetBy(dx: x, dy: 0)
            let text = region.text(expanded: expanded)
            switch region.kind {
            case .toggle:
                element.accessibilityTraits = region.isSelected == true ? [.button, .selected] : .button
                element.accessibilityLabel = text
                // The trait already says selected.
                element.accessibilityValue = region.isSelected == nil ? region.toggleValue(expanded: expanded) : nil
            case .picture(let slot):
                element.accessibilityTraits = .button
                element.accessibilityLabel = text
                element.accessibilityValue = nil
                element.viewerSource = slot.source
                element.siblings = slot.siblings
            case .image(let slot):
                guard let image = InlineImageAccessibility(slot: slot, thumbnail: thumbnails[slot.path ?? ""]) else { continue }
                element.accessibilityIdentifier = image.id
                element.accessibilityTraits = image.isButton ? .button : .staticText
                element.accessibilityLabel = image.label
                element.accessibilityValue = image.value
                element.viewerSource = image.isButton ? slot.path.map(ImageViewerItem.Source.file) : nil
            case .text, .container:
                element.accessibilityTraits = .staticText
                element.accessibilityLabel = text
                element.accessibilityValue = text
            }
        }
        var views: [UIView] = []
        if let retryButton, !retryButton.isHidden { views.append(retryButton) }
        if let openTaskButton, !openTaskButton.isHidden { views.append(openTaskButton) }
        if let landingButton, !landingButton.isHidden { views.append(landingButton) }
        if let archiveButton, !archiveButton.isHidden { views.append(archiveButton) }
        if let host = attachmentHost, !host.view.isHidden { views.append(host.view) }
        views += openDiffButtons.filter { !$0.isHidden } as [UIView]
        views += loadOutputButtons.filter { !$0.isHidden } as [UIView]
        views += copyButtons.filter { !$0.isHidden } as [UIView]
        views += clipViews.filter { !$0.isHidden } as [UIView]
        contentView.accessibilityElements = regionElements + views
    }

    private final class RegionElement: UIAccessibilityElement {
        weak var cell: TranscriptDrawnUICell?
        var toggleKey: (String, Bool)?
        /// A picture or loaded file image: activating it opens it in the viewer (zooming from the element), as a tap does.
        var viewerSource: ImageViewerItem.Source?
        var siblings: ImageViewerItem.Siblings?

        override func accessibilityActivate() -> Bool {
            guard let cell else { return false }
            if let viewerSource, let files = cell.files {
                files.view(viewerSource, siblings: siblings, from: accessibilityFrame)
                return true
            }
            guard let toggleKey else { return false }
            cell.onToggle?(toggleKey.0, toggleKey.1)
            return true
        }
    }
}

/// A row not laid out yet (#742's placeholder): empty at `TranscriptColumn.placeholderHeight`.
final class TranscriptPlaceholderUICell: UICollectionViewCell {
    static let reuseIdentifier = "transcript-placeholder-cell"
}

/// The Load earlier row (#984, `TranscriptLoadEarlierCell`'s twin): a button, a spinner while a page loads.
final class TranscriptLoadEarlierUICell: UICollectionViewCell {
    static let reuseIdentifier = "transcript-load-earlier-cell"
    /// A button centred with `TranscriptGap.related` above and below, as the Mac's.
    static let height = 32 + 2 * TranscriptGap.related

    var onPress: (() -> Void)?
    var isLoading = false {
        didSet {
            button.isHidden = isLoading
            if isLoading { spinner.startAnimating() } else { spinner.stopAnimating() }
        }
    }

    private let button: UIButton = {
        var configuration = UIButton.Configuration.plain()
        configuration.title = String(localized: "Load earlier", bundle: .module)
        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "load-earlier"
        return button
    }()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        button.addAction(UIAction { [weak self] _ in self?.onPress?() }, for: .primaryActionTriggered)
        spinner.hidesWhenStopped = true
        contentView.addSubview(button)
        contentView.addSubview(spinner)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.sizeToFit()
        button.center = CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY)
        spinner.center = button.center
    }
}
#endif
