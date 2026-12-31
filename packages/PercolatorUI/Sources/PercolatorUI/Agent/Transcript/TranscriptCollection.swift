#if os(iOS)
import PercolatorProtocol
import SwiftUI
import UIKit

/// The transcript's iOS container (#984, twin of `TranscriptTable`): a `UICollectionView` of drawn cells over layouts
/// built off main (ADR 0014), each at its layout's height (`TranscriptStackGeometry` over the core's heights, never
/// self-sized or estimated). The shared `TranscriptHostCore` keeps the bottom (pinned) or the reading position through
/// every change; this side measures and moves the collection view.
struct TranscriptCollection: UIViewRepresentable {
    let rows: TranscriptRows
    let isTurnActive: Bool
    let retry: (() -> Void)?
    let showsLoadEarlier: Bool
    let isLoadingOlder: Bool
    let loadOlder: (@MainActor @Sendable () async -> Bool)?
    let followRequest: Int
    let jumpRequest: Int
    let memory: TranscriptMemory?
    var reveal: TranscriptReveal?
    /// How far the nav bar covers the view's top (#1262): added to the top spacer.
    var obscuredTop = 0.0
    /// How far the composer covers the view's bottom (#1105): added to the bottom spacer.
    var obscuredBottom = 0.0
    @Binding var jumpPill: JumpPillState.Mirror

    func makeCoordinator() -> TranscriptCollectionCoordinator { TranscriptCollectionCoordinator() }

    func makeUIView(context: Context) -> TranscriptCollectionView {
        context.coordinator.makeCollectionView(switchProbe: context.environment.sessionSwitchProbe)
    }

    func updateUIView(_ view: TranscriptCollectionView, context: Context) {
        let coordinator = context.coordinator
        coordinator.core.jumpPill = $jumpPill
        coordinator.core.environmentReducesMotion = context.environment.accessibilityReduceMotion
        coordinator.core.textMotion = context.environment.textMotion
        coordinator.setSideInset(Double(AgentSurfaceRules.blockInset(context.environment.horizontalSizeClass)))
        coordinator.setObscuredTop(obscuredTop)
        coordinator.setObscuredBottom(obscuredBottom)
        coordinator.update(TranscriptCollectionCoordinator.Input(
            rows: rows, isTurnActive: isTurnActive, retry: retry, showsLoadEarlier: showsLoadEarlier,
            isLoadingOlder: isLoadingOlder, loadOlder: loadOlder, followRequest: followRequest, jumpRequest: jumpRequest,
            memory: memory, openTask: context.environment.openTask, taskKeys: context.environment.taskKeysByToolUse,
            openLanding: context.environment.openLanding, archiveLanded: context.environment.archiveLanded,
            loadToolResults: context.environment.loadToolResults,
            diffOpener: context.environment.diffOpener, messageActionContext: context.environment.messageActionContext,
            linkPreviewer: context.environment.linkPreviewer, providerInfo: context.environment.providerInfo, transcriptAttachments: context.environment.transcriptAttachments,
            transcriptFiles: context.environment.transcriptFiles, transcriptLayouts: context.environment.transcriptLayouts,
            catchesUp: context.environment.transcriptCatchesUp, pendingQuestionHost: context.environment.pendingQuestionHost,
            reveal: reveal, foldsTurns: context.environment.transcriptFoldsTurns, fillsView: context.environment.transcriptFillsView, cutTurn: context.environment.transcriptCutTurn,
            turnStartedAt: context.environment.transcriptTurnStartedAt,
            commands: context.environment.knownCommands))
    }

    static func dismantleUIView(_ view: TranscriptCollectionView, coordinator: TranscriptCollectionCoordinator) {
        coordinator.dismantle()
    }
}

/// The collection view: tells its coordinator when its size changes (a width lays rows out again; a height, the
/// keyboard or a growing composer, keeps a pinned end in view).
final class TranscriptCollectionView: UICollectionView {
    weak var coordinator: TranscriptCollectionCoordinator?
    private var lastSize = CGSize.zero

    override func layoutSubviews() {
        if bounds.size != lastSize {
            let old = lastSize
            lastSize = bounds.size
            coordinator?.sizeChanged(from: old, to: bounds.size)
        }
        super.layoutSubviews()
    }

    override init(frame: CGRect, collectionViewLayout layout: UICollectionViewLayout) {
        super.init(frame: frame, collectionViewLayout: layout)
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.coordinator?.contentSizeCategoryChanged()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Places the items one under the other at the coordinator's geometry; cells reach `outset` past each side (#718).
final class TranscriptCollectionLayout: UICollectionViewLayout {
    weak var coordinator: TranscriptCollectionCoordinator?

    private var geometry: TranscriptStackGeometry { coordinator?.geometry ?? TranscriptStackGeometry() }
    private var outset: Double { coordinator?.outset ?? 0 }

    override var collectionViewContentSize: CGSize {
        CGSize(width: collectionView?.bounds.width ?? 0, height: geometry.contentHeight)
    }

    private func attributes(_ index: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
        let width = Double(collectionView?.bounds.width ?? 0) + 2 * outset
        // The cell draws over its row's gap below (#1338); the gap is empty space (iOS has no strip).
        attributes.frame = geometry.contentRect(ofItem: index, width: width).offsetBy(dx: -outset, dy: 0)
        return attributes
    }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let shown = geometry.items(from: Double(rect.minY), to: Double(rect.maxY))
        return shown.map(attributes)
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.item < geometry.count else { return nil }
        return attributes(indexPath.item)
    }

    /// Changes snap (#643 F adds motion): items appear and go where they are, never fading or sliding in.
    override func initialLayoutAttributesForAppearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        layoutAttributesForItem(at: itemIndexPath)
    }

    override func finalLayoutAttributesForDisappearingItem(at itemIndexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        nil
    }

    /// Scrolling moves nothing; a new width is the coordinator's width pass.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        abs(newBounds.width - (collectionView?.bounds.width ?? 0)) >= 0.5
    }
}

/// The collection view's data source and delegate (#984): the UIKit adapter over the shared `TranscriptHostCore`, as
/// `TranscriptTableCoordinator` is the NSTableView one. Item `i` is index path `(0, i)`; the top inset is the geometry's.
@MainActor
final class TranscriptCollectionCoordinator: NSObject, UICollectionViewDataSource, UICollectionViewDelegate {
    struct Input {
        var rows: TranscriptRows
        var isTurnActive: Bool
        var retry: (() -> Void)?
        var showsLoadEarlier: Bool
        var isLoadingOlder: Bool
        var loadOlder: (@MainActor @Sendable () async -> Bool)?
        var followRequest: Int
        var jumpRequest: Int
        var memory: TranscriptMemory?
        var openTask: ((String) -> Void)?
        var taskKeys: [String: String]
        var openLanding: ((LandingSummary) -> Void)?
        var archiveLanded: (@MainActor () -> Void)?
        /// Fetches left-out tool results (#1704).
        var loadToolResults: LeftOutResults.Loader?
        var diffOpener: DiffOpener?
        var messageActionContext: MessageActionContext
        var linkPreviewer: LinkPreviewer?
        var providerInfo: ProviderInfo?
        var transcriptAttachments: TranscriptAttachments?
        var transcriptFiles: TranscriptFiles?
        var transcriptLayouts: TranscriptLayoutSource?
        var catchesUp = false
        var pendingQuestionHost: PendingQuestionHost?
        var reveal: TranscriptReveal?
        /// Each turn's work folds under its prompt (#1508, `transcriptFoldsTurns`).
        var foldsTurns = false
        /// Rows shorter than the view load older pages by themselves (#1704, `transcriptFillsView`).
        var fillsView = false
        /// The turn the rows start inside (#1610, `transcriptCutTurn`).
        var cutTurn: CutTurn?
        /// When the running turn began (#1668, `transcriptTurnStartedAt`).
        var turnStartedAt: Date?
        /// The commands prompts tint (#1712, `knownCommands`).
        var commands = KnownCommands()
    }

    let core: TranscriptHostCore
    private(set) weak var collectionView: TranscriptCollectionView?
    private(set) var layout = TranscriptCollectionLayout()
    /// Where the items sit (the core's heights): what the layout places and the viewport reads.
    private(set) var geometry = TranscriptStackGeometry()
    /// How far cells reach past each side (`TranscriptColumn.cellOutset`).
    private(set) var outset = 0.0

    private var retry: (() -> Void)?
    private var loadOlder: (@MainActor @Sendable () async -> Bool)?
    private var openTask: ((String) -> Void)?
    private var openLanding: ((LandingSummary) -> Void)?
    private var archiveLanded: (@MainActor () -> Void)?
    /// The latest landed card's Archive Session (#1632), through the coordinator as every action.
    private var landingArchive: LandingArchive? {
        guard archiveLanded != nil, let row = core.archivableLanding else { return nil }
        return LandingArchive(row: row) { [weak self] in self?.archiveLanded?() }
    }
    private var taskKeys: [String: String] = [:]
    private var commands = KnownCommands()
    private var diffOpener: DiffOpener?
    private var messageActionContext = MessageActionContext()
    private var linkPreviewer: LinkPreviewer?
    /// A link's system open and the ask before a non-web one (`LinkOpener`; tests replace them).
    var openSystemLink: @MainActor (URL) -> Void = { UIApplication.shared.open($0) }
    var confirmLink: @MainActor (URL) async -> Bool = LinkOpener.ask
    private var providerInfo: ProviderInfo?
    private var transcriptAttachments: TranscriptAttachments?
    private var transcriptFiles: TranscriptFiles?
    private var isLoadingOlder = false
    /// The kept request cards (#939), one per pending request, and what they host.
    private var pendingHost: PendingQuestionHost?
    private(set) var pendingCards: [String: TranscriptPendingQuestionView] = [:]
    private var followLink: CADisplayLink?
    /// A turn fold's change (#1508): what was in view before it, then the pictures playing it.
    private var foldPicture: UIView?
    private var foldSlide: TranscriptFoldSlideView?
    /// The jump flash's tint (#1085, `TranscriptTable+Highlight`'s twin): the collection view's own, over the row.
    private(set) var highlightView: UIView?
    private var widthPassScheduled = false
    /// The width the last width pass sized the rows at: `viewportWidth` once there was one (#1241).
    private var sizedWidth = 0.0
    /// The drawn cells the collection view has handed out (counted once each: `Counters.drawnCellsMade`).
    private var madeCells = Set<ObjectIdentifier>()
    /// Ends the session switch this transcript was made (or retargeted) for once it has drawn rows (#626, #796).
    private var switchWatch: SessionSwitchWatch

    init(switchProbe: SessionSwitchProbe = .shared, layoutStore: TranscriptLayoutStore? = nil) {
        core = TranscriptHostCore(layoutStore: layoutStore)
        switchWatch = SessionSwitchWatch(probe: switchProbe)
        super.init()
        core.viewport = self
        core.onTurnFoldToggle = { [weak self] in self?.refold() }
    }

    /// The last update's input: a turn fold opened or closed updates again with it (#1508).
    private var lastInput: Input?

    private func refold() {
        // The newest input: one a focused pending card deferred, else the last applied.
        if let input = deferredInput ?? lastInput { update(input) }
    }

    // MARK: Setup

    /// `switchProbe` (the environment's, set only by tests) replaces the one given at init, before anything was watched.
    func makeCollectionView(switchProbe: SessionSwitchProbe? = nil) -> TranscriptCollectionView {
        if let switchProbe, switchProbe !== switchWatch.probe { switchWatch = SessionSwitchWatch(probe: switchProbe) }
        switchWatch.mark(.transcriptMake)
        layout.coordinator = self
        let view = TranscriptCollectionView(frame: .zero, collectionViewLayout: layout)
        view.coordinator = self
        view.backgroundColor = .clear
        view.contentInsetAdjustmentBehavior = .never
        view.alwaysBounceVertical = true
        view.showsHorizontalScrollIndicator = false
        view.keyboardDismissMode = .interactive
        view.allowsSelection = false
        view.isPrefetchingEnabled = false
        view.register(TranscriptDrawnUICell.self, forCellWithReuseIdentifier: TranscriptDrawnUICell.reuseIdentifier)
        view.register(TranscriptPlaceholderUICell.self, forCellWithReuseIdentifier: TranscriptPlaceholderUICell.reuseIdentifier)
        view.register(TranscriptLoadEarlierUICell.self, forCellWithReuseIdentifier: TranscriptLoadEarlierUICell.reuseIdentifier)
        view.register(TranscriptPendingQuestionUICell.self,
                      forCellWithReuseIdentifier: TranscriptPendingQuestionUICell.reuseIdentifier)
        view.dataSource = self
        view.delegate = self
        // On the collection view only (never the representable: two matches).
        view.accessibilityIdentifier = "transcript"
        collectionView = view
        core.bodySize = Self.bodySize(view.traitCollection)
        return view
    }

    func dismantle() {
        deferredInput = nil
        stopFollowFrames()
        core.close()
    }

    /// Prose body size at the content size category (Dynamic Type): `.body`'s.
    static func bodySize(_ traits: UITraitCollection) -> Double {
        Double(UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize)
    }

    // MARK: Updates

    /// The newest update held back while a card's field had the keyboard (`update`).
    private var deferredInput: Input?

    /// Rows reloaded or removed, a card dropped: UIKit resigns a card's focused field, and the surface's hosting view
    /// then reads its own graph, mid-update in `updateUIView`: AttributeGraph cycles forever (the app froze on Submit
    /// with a note typed). While a card's field has the keyboard the update waits for the next turn, outside SwiftUI's.
    func update(_ input: Input) {
        guard pendingCards.values.contains(where: \.holdsFirstResponder) else {
            deferredInput = nil
            applyUpdate(input)
            return
        }
        let scheduled = deferredInput != nil
        deferredInput = input
        guard !scheduled else { return }
        perform { [weak self] in
            guard let self, let input = deferredInput else { return }
            deferredInput = nil
            applyUpdate(input)
        }
    }

    private func applyUpdate(_ input: Input) {
        lastInput = input
        core.counters.updates += 1
        // Another agent (ADR 0016): everything below runs as a new host's first update.
        let retargets = core.hasUpdated && input.transcriptLayouts?.agent != core.layoutSource?.agent
        if retargets { retarget() }
        let leading = input.showsLoadEarlier && input.loadOlder != nil ? 1 : 0
        let begun = core.begin(TranscriptHostCore.Update(
            rows: core.foldTurns(input.rows, isTurnActive: input.isTurnActive, folds: input.foldsTurns,
                                  turnStartedAt: input.turnStartedAt, cut: input.cutTurn),
            isTurnActive: input.isTurnActive, followRequest: input.followRequest,
            jumpRequest: input.jumpRequest, memory: input.memory, catchesUp: input.catchesUp, showsLoadEarlier: leading == 1,
            reveal: input.reveal))
        if !input.rows.isEmpty { switchWatch.mark(.transcriptFill) }
        let endsSwitch = switchWatch.firstRows(!input.rows.isEmpty)
        let contextChanged = input.isLoadingOlder != isLoadingOlder || (input.retry == nil) != (retry == nil)
            || (input.openTask == nil) != (openTask == nil) || (input.openLanding == nil) != (openLanding == nil) || input.taskKeys != taskKeys
            || input.commands != commands
            || (input.archiveLanded == nil) != (archiveLanded == nil)
            || (input.loadToolResults == nil) != (core.loadToolResults == nil)
            || input.diffOpener?.root != diffOpener?.root || input.providerInfo != providerInfo
            || input.transcriptAttachments !== transcriptAttachments || input.transcriptFiles !== transcriptFiles
        retry = input.retry
        loadOlder = input.loadOlder
        openTask = input.openTask
        openLanding = input.openLanding
        archiveLanded = input.archiveLanded
        taskKeys = input.taskKeys
        commands = input.commands
        diffOpener = input.diffOpener
        providerInfo = input.providerInfo
        transcriptAttachments = input.transcriptAttachments
        transcriptFiles = input.transcriptFiles
        messageActionContext = input.messageActionContext
        linkPreviewer = input.linkPreviewer
        isLoadingOlder = input.isLoadingOlder
        core.loadOlder = input.loadOlder
        core.loadToolResults = input.loadToolResults
        core.isLoadingOlder = input.isLoadingOlder
        core.fillsShortViews = input.fillsView
        core.layoutSource = input.transcriptLayouts
        core.linksFiles = transcriptFiles != nil
        core.providerInfo = providerInfo
        core.diffRoot = diffOpener?.root
        pendingHost = input.pendingQuestionHost  // before the rows: a cell made for them shows it
        // Folded again: a resumed agent's open folds are restored in `begin`.
        let rows = core.foldTurns(input.rows, isTurnActive: input.isTurnActive, folds: input.foldsTurns,
                                  turnStartedAt: input.turnStartedAt, cut: input.cutTurn)
        let diff = core.applyRows(rows, leading: leading, replacing: retargets, resuming: begun.resumed)
        updatePendingCards()
        core.rowsApplied()
        if contextChanged, !diff.isFullReplace { refreshCells(nil, turning: false) }
        core.requestLayoutsIfStale()
        core.finish(begun, diff: diff)
        // The commit that draws this update ends the switch (#796; UIKit has no later display pass to wait for).
        if endsSwitch { switchWatch.endAfterCommit() }
    }

    /// Shown another agent (ADR 0016): the core starts over and so do the kept cards and the switch watch.
    private func retarget() {
        core.retarget()
        switchWatch = SessionSwitchWatch(probe: switchWatch.probe)
        switchWatch.mark(.transcriptMake)
        for card in pendingCards.values { card.removeFromSuperview() }
        pendingCards.removeAll()
    }

    /// The side inset (16 pt compact, 24 pt regular, #718): cells reach past the sides so content starts there.
    func setSideInset(_ inset: Double) {
        let outset = TranscriptColumn.cellOutset(forInset: inset)
        guard outset != self.outset else { return }
        self.outset = outset
        scheduleWidthPass()
    }

    /// How far the nav bar covers the view's top (#1262): the top spacer grows by it, the scroll indicator starts below it,
    /// so the first row opens clear of the bar and scrolls under its glass.
    func setObscuredTop(_ inset: Double) {
        let inset = max(0, inset.rounded())
        guard inset != core.obscuredTop else { return }
        collectionView?.verticalScrollIndicatorInsets.top = inset
        _ = core.setObscuredTop(inset)
    }

    /// How far the composer covers the view's bottom (#1105): the bottom spacer grows by it, the scroll indicator ends
    /// above it.
    func setObscuredBottom(_ inset: Double) {
        let inset = max(0, inset.rounded())
        guard inset != core.obscuredBottom else { return }
        collectionView?.verticalScrollIndicatorInsets.bottom = inset
        _ = core.setObscuredBottom(inset)
    }

    // MARK: Links and message actions

    /// A drawn link's tap or Open Link (#985, `LinkOpener` as the Mac table's; no modifier on iOS).
    func openLink(_ url: URL) {
        LinkOpener(previewer: linkPreviewer, files: transcriptFiles, inherited: openSystemLink, confirm: confirmLink)
            .open(url, commandDown: false)
    }

    /// A long-press on a row (#985, `TranscriptRowMenu` as the Mac's right-click): over a link Open Link and Copy Link
    /// (titled with where it goes), then a message row's actions (#1084: Fork from Here on a finished turn's reply); no
    /// menu without either. The preview is the message's part of the cell (`liftPreview`).
    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let indexPath = indexPaths.first, core.items.indices.contains(indexPath.item) else { return nil }
        let link = (collectionView.cellForItem(at: indexPath) as? TranscriptDrawnUICell).flatMap { cell in
            cell.link(at: cell.contentView.convert(point, from: collectionView))
        }
        let menu = core.rowMenu(ofItem: indexPath.item, link: link, context: messageActionContext)
        guard !menu.isEmpty else { return nil }
        let rowID = core.items[indexPath.item].id
        let pasteboard = messageActionContext.pasteboard
        let sections = menu.sections.map { section in
            UIMenu(options: .displayInline, children: section.map { entry in
                let action = UIAction(title: entry.title, image: UIImage(systemName: entry.symbol)) { [weak self] _ in
                    entry.perform(openLink: { self?.openLink($0) }, pasteboard: pasteboard)
                }
                action.attributes = entry.isEnabled ? [] : .disabled
                action.accessibilityIdentifier = entry.accessibilityID(rowID: rowID)
                return action
            })
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: menu.title ?? "", children: sections)
        }
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
        highlightPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        liftPreview(collectionView, indexPath)
    }

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfiguration configuration: UIContextMenuConfiguration,
        dismissalPreviewForItemAt indexPath: IndexPath
    ) -> UITargetedPreview? {
        liftPreview(collectionView, indexPath)
    }

    /// The drawn cell cut to `TranscriptCellPlacement.lift`, over the page's colour (a bubble's fill is translucent);
    /// nil (the system's, of the whole cell) for a cell not shown.
    private func liftPreview(_ collectionView: UICollectionView, _ indexPath: IndexPath) -> UITargetedPreview? {
        guard let cell = collectionView.cellForItem(at: indexPath) as? TranscriptDrawnUICell, cell.window != nil,
              let layout = cell.rowLayout else { return nil }
        let lifts = TranscriptCellPlacement.lift(layout, expansion: cell.shownExpansion, width: Double(cell.bounds.width))
        guard !lifts.isEmpty else { return nil }
        let path = UIBezierPath()
        for lift in lifts { path.append(UIBezierPath(roundedRect: lift.rect, cornerRadius: lift.radius)) }
        let parameters = UIPreviewParameters()
        parameters.visiblePath = path
        parameters.backgroundColor = .systemBackground
        return UITargetedPreview(view: cell, parameters: parameters)
    }

    // MARK: Data source

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { core.items.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let index = indexPath.item
        core.counters.viewRequests += 1
        guard index < core.items.count else { return placeholder(collectionView, indexPath) }
        switch core.items[index] {
        case .bottom: return placeholder(collectionView, indexPath)
        case .loadEarlier:
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TranscriptLoadEarlierUICell.reuseIdentifier,
                                                          for: indexPath) as! TranscriptLoadEarlierUICell  // swiftlint:disable:this force_cast
            cell.isLoading = isLoadingOlder
            cell.onPress = { [weak self] in self?.loadEarlier() }
            return cell
        case .row: break
        }
        switch core.kind(ofItem: index) {
        case .hosted(let pending):
            let cell = collectionView.dequeueReusableCell(withReuseIdentifier: TranscriptPendingQuestionUICell.reuseIdentifier,
                                                          for: indexPath) as! TranscriptPendingQuestionUICell  // swiftlint:disable:this force_cast
            if let card = pendingCard(pending) { cell.show(card) }
            return cell
        case .drawn(let layout), .waiting(.some(let layout)):
            let reused = collectionView.dequeueReusableCell(withReuseIdentifier: TranscriptDrawnUICell.reuseIdentifier, for: indexPath)
            let cell = reused as! TranscriptDrawnUICell  // swiftlint:disable:this force_cast
            if madeCells.insert(ObjectIdentifier(cell)).inserted { core.counters.drawnCellsMade += 1 }
            prepare(cell, layout, id: core.items[index].id)
            return cell
        case .waiting(.none):
            core.counters.placeholders += 1
            return placeholder(collectionView, indexPath)
        }
    }

    private func placeholder(_ collectionView: UICollectionView, _ indexPath: IndexPath) -> UICollectionViewCell {
        collectionView.dequeueReusableCell(withReuseIdentifier: TranscriptPlaceholderUICell.reuseIdentifier, for: indexPath)
    }

    /// `cell` set up to show row `id` with `layout`.
    private func prepare(_ cell: TranscriptDrawnUICell, _ layout: RowLayout, id: String) {
        let entersLive = core.shows(layout, id: id)
        if cell.agentEpoch != core.agentEpoch + 1 {
            // Last used for another agent (or new): its row is not this one, even under the same id.
            cell.agentEpoch = core.agentEpoch + 1
            cell.forgetRow()
        }
        configure(cell, quiet: core.isQuiet(id))
        cell.onToggle = { [weak self] key, defaultValue in self?.core.rowState.toggle(key, default: defaultValue) }
        cell.onEnter = { [weak self] id in self?.core.rowState.markEntered(id) ?? false }
        cell.entersLive = entersLive
        cell.show(layout, expansion: core.expansion(of: layout))
        cell.entersLive = false
        if let index = core.indexByID[id] { core.spendQuiet(index, shown: layout) }
    }

    /// `quiet`: the row shows a catch-up's content (`quietRows`): drawn as laid out, no reveal.
    private func configure(_ cell: TranscriptDrawnUICell, quiet: Bool = false) {
        core.counters.cellConfigures += 1
        cell.files = transcriptFiles
        cell.attachments = transcriptAttachments
        cell.reduceMotion = core.reduceMotion
        cell.revealsStreaming = core.textMotion && !quiet
        cell.retry = retry == nil ? nil : { [weak self] in self?.retry?() }
        cell.openTask = openTask == nil ? nil : { [weak self] key in self?.openTask?(key) }
        cell.openLanding = openLanding == nil ? nil : { [weak self] landing in self?.openLanding?(landing) }
        cell.archiveLanding = landingArchive
        cell.taskKeys = taskKeys
        cell.commands = commands
        cell.loadOutput = core.loadToolResults == nil ? nil : { [weak self] tool in self?.core.loadToolResults?([tool], true) }
        cell.openDiff = diffOpener == nil ? nil : { [weak self] path in self?.diffOpener?.open(path) }
        cell.pasteboard = messageActionContext.pasteboard
        cell.openLink = { [weak self] url in self?.openLink(url) }
    }

    // MARK: Pending request cards

    private func pendingCard(_ pending: PendingQuestion) -> TranscriptPendingQuestionView? {
        guard let host = pendingHost else { return nil }
        if let card = pendingCards[pending.id] { return card }
        let card = TranscriptPendingQuestionView(pending: pending, host: host)
        card.onHeight = { [weak self] id, _ in self?.pendingCardHeightChanged(id) }
        pendingCards[pending.id] = card
        return card
    }

    /// The kept cards take the current host and request; cards of requests no row shows any more go.
    private func updatePendingCards() {
        var shown: [String: PendingQuestion] = [:]
        for item in core.items {
            if case .row(.pendingQuestion(let pending)) = item { shown[pending.id] = pending }
        }
        for (id, card) in pendingCards {
            if let pending = shown[id], let pendingHost {
                card.update(pending: pending, host: pendingHost)
            } else {
                card.removeFromSuperview()
                pendingCards[id] = nil
            }
        }
    }

    /// The card's height in the current width (no host: an empty 1 pt row).
    func pendingCardHeight(_ pending: PendingQuestion) -> Double {
        guard let card = pendingCard(pending) else { return 1 }
        return max(viewportWidth > 0 ? card.measure(width: viewportWidth) : (card.measured ?? 0), 1)
    }

    /// The card grew or shrank (an option's Other field, the note): the row follows, animated as the card's own change
    /// is (`Motion.toggle`); a pinned view keeps the bottom.
    private func pendingCardHeightChanged(_ id: String) {
        guard let index = core.indexByID[id], abs(core.height(ofItem: index) - geometry.height(ofItem: index)) > 0.5 else { return }
        core.changeHeights(IndexSet(integer: index), duration: Motion.toggleDuration(reduceMotion: core.reduceMotion))
    }

    // MARK: Scrolling and size

    func scrollViewDidScroll(_ scrollView: UIScrollView) { core.scrolled() }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { core.liveScrollStarted() }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { core.liveScrollEnded() }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { core.liveScrollEnded() }

    /// The status bar tap scrolls to the top: the person's scroll, unpinning as any scroll up does.
    func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool {
        core.liveScrollStarted()
        return true
    }

    func scrollViewDidScrollToTop(_ scrollView: UIScrollView) { core.liveScrollEnded() }

    func sizeChanged(from old: CGSize, to new: CGSize) {
        if abs(old.width - new.width) >= 0.5 { scheduleWidthPass() }
        if abs(old.height - new.height) >= 0.5 { core.viewportHeightChanged() }
    }

    private func scheduleWidthPass() {
        guard !widthPassScheduled, collectionView != nil else { return }
        widthPassScheduled = true
        core.onNextTurn { [weak self] _ in self?.runWidthPass() }
    }

    /// The width changed: rows take their layouts at the new column and the anchor (or the bottom) keeps its place.
    private func runWidthPass() {
        widthPassScheduled = false
        guard let collectionView, collectionView.bounds.width > 0 else { return }
        sizedWidth = Double(collectionView.bounds.width) + 2 * outset
        core.holdableReply = nil
        let anchor = core.currentAnchor()
        core.isAdjusting = true
        rebuildGeometry()
        layout.invalidateLayout()
        fitDocument()
        core.restore(anchor, eligible: nil)
        core.isAdjusting = false
        placeHighlight()
        core.requestLayoutsIfStale()
        core.observeGeometry()
    }

    /// Dynamic Type changed: rows lay out at the new body size (the store keeps the old size's per its LRU).
    func contentSizeCategoryChanged() {
        guard let collectionView else { return }
        core.bodySize = Self.bodySize(collectionView.traitCollection)
        core.requestLayoutsIfStale()
    }

    // MARK: Load earlier

    @discardableResult func loadEarlier() -> Task<Void, Never>? { core.loadEarlier(loadOlder) }

    // MARK: Geometry

    /// Every item's height from the core, the top inset its.
    func rebuildGeometry() {
        geometry.topInset = core.topInset
        geometry.replace(heights: core.items.indices.map(core.height(ofItem:)), gaps: core.items.indices.map(core.gap(belowItem:)))
    }

    @objc fileprivate func followFrame(_ link: CADisplayLink) { core.stepFollow() }

    fileprivate func withoutAnimation(_ change: () -> Void) {
        UIView.performWithoutAnimation(change)
    }
}

// MARK: - Viewport

extension TranscriptCollectionCoordinator: TranscriptViewport {
    var hasView: Bool { collectionView != nil }
    var visibleTop: Double { Double(collectionView?.contentOffset.y ?? 0) }
    var contentHeight: Double { geometry.contentHeight }
    var viewportHeight: Double { Double(collectionView?.bounds.height ?? 0) }
    /// The cells' width: the transcript's plus the outsets, as the last width pass took it (before the first, the
    /// view's): a change takes effect in its pass (#1241).
    var viewportWidth: Double {
        if sizedWidth > 0 { return sizedWidth }
        guard let collectionView, collectionView.bounds.width > 0 else { return 0 }
        return Double(collectionView.bounds.width) + 2 * outset
    }
    var isInWindow: Bool { collectionView?.window != nil }
    var isInLiveResize: Bool { false }

    func top(ofItem index: Int) -> Double { geometry.top(ofItem: index) }
    func shownHeight(ofItem index: Int) -> Double { geometry.height(ofItem: index) }
    func hit(atOffset y: Double) -> TranscriptViewportHit { geometry.hit(atOffset: y) }

    func itemsInView() -> Range<Int> { geometry.items(from: visibleTop, to: visibleTop + viewportHeight) }

    func hostedHeight(_ pending: PendingQuestion) -> Double { pendingCardHeight(pending) }
    var loadEarlierHeight: Double { TranscriptLoadEarlierUICell.height }

    func setOffset(_ offset: Double) {
        guard let collectionView else { return }
        let maximum = max(0, geometry.contentHeight - Double(collectionView.bounds.height))
        collectionView.contentOffset = CGPoint(x: 0, y: min(max(0, offset), maximum))
    }

    func apply(_ diff: TranscriptItemDiff, mode: TranscriptCommitMode, fading: IndexSet) {
        guard let collectionView else { return }
        // #186: pictures of the shown fading rows stay where they were and fade out; the rows go with the change.
        // Another agent's rows (a retarget) or every row anew: pictures still fading belong to the rows before.
        if diff.isFullReplace { for ghost in collectionView.subviews where ghost is TranscriptFadeGhost { ghost.removeFromSuperview() } }
        let ghosts = fading.compactMap { index -> UIView? in
            guard let cell = collectionView.cellForItem(at: IndexPath(item: index, section: 0)),
                  let picture = cell.snapshotView(afterScreenUpdates: false) else { return nil }
            let ghost = TranscriptFadeGhost(frame: cell.frame)
            picture.frame = ghost.bounds
            ghost.addSubview(picture)
            return ghost
        }
        defer { fadeOut(ghosts) }
        rebuildGeometry()
        withoutAnimation {
            switch mode {
            case .reload, .renumber:
                // A renumber keeps cells: `reloadData` dequeues the shown ones again, each retaking the row now at its index.
                collectionView.reloadData()
            case .incremental:
                let known = collectionView.numberOfItems(inSection: 0)
                guard known - diff.removed.count + diff.inserted.count == core.items.count else {
                    // Never loaded with the old items (out of a window): nothing to move.
                    collectionView.reloadData()
                    return
                }
                if !diff.removed.isEmpty || !diff.inserted.isEmpty {
                    collectionView.performBatchUpdates {
                        collectionView.deleteItems(at: diff.removed.map { IndexPath(item: $0, section: 0) })
                        collectionView.insertItems(at: diff.inserted.map { IndexPath(item: $0, section: 0) })
                    }
                }
                // In place: drawn rows keep their last layout until the new one lands.
                if !diff.reloaded.isEmpty { refreshCells(diff.reloaded, turning: false) }
            }
            collectionView.layoutIfNeeded()
        }
        placeHighlight()
    }

    private func fadeOut(_ ghosts: [UIView]) {
        guard let collectionView, !ghosts.isEmpty else { return }
        for ghost in ghosts { collectionView.addSubview(ghost) }
        UIView.animate(withDuration: Motion.toggleDuration(reduceMotion: false)) {
            for ghost in ghosts { ghost.alpha = 0 }
        } completion: { _ in
            for ghost in ghosts { ghost.removeFromSuperview() }
        }
    }

    func beginFoldSlide(top: Double) {
        endFoldSlide()
        guard let collectionView, collectionView.window != nil else { return }
        let strip = foldStrip(top: top, in: collectionView)
        guard strip.height >= 1 else { return }
        foldPicture = collectionView.resizableSnapshotView(from: strip, afterScreenUpdates: false, withCapInsets: .zero)
    }

    func runFoldSlide(top: Double, growth: Double, duration: Double) {
        guard let before = foldPicture, let collectionView else { return }
        foldPicture = nil
        let strip = foldStrip(top: top, in: collectionView)
        guard duration > 0, let slide = TranscriptFoldSlide(top: Double(strip.minY), viewBottom: Double(strip.maxY),
                                                            width: Double(strip.width), growth: growth),
              let after = collectionView.resizableSnapshotView(from: strip, afterScreenUpdates: true, withCapInsets: .zero)
        else { return }
        let covered = collectionView.visibleCells.filter { $0.frame.minY >= strip.minY - 0.5 }.map(\.contentView)
        let view = TranscriptFoldSlideView(slide, open: slide.opens ? after : before, closed: slide.opens ? before : after,
                                           covering: covered)
        collectionView.addSubview(view)
        foldSlide = view
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
            view.end()
        } completion: { [weak self, weak view] _ in
            if let self, let view, self.foldSlide === view { self.endFoldSlide() }
        }
    }

    func endFoldSlide() {
        foldPicture = nil
        foldSlide?.uncover()
        foldSlide = nil
    }

    /// What is in view under `top`.
    private func foldStrip(top: Double, in collectionView: UICollectionView) -> CGRect {
        let visible = collectionView.bounds
        let top = max(CGFloat(top), visible.minY)
        return CGRect(x: 0, y: top, width: visible.width, height: max(visible.maxY - top, 0))
    }

    func noteHeights(ofItems items: IndexSet, includingTop: Bool, duration: Double, completion: (@MainActor () -> Void)?) {
        guard let collectionView else { return }
        geometry.topInset = core.topInset
        var changes: [Int: Double] = [:], gaps: [Int: Double] = [:]
        for index in items where index < core.items.count {
            changes[index] = core.height(ofItem: index)
            gaps[index] = core.gap(belowItem: index)
        }
        geometry.setHeights(changes, gaps: gaps)
        layout.invalidateLayout()
        guard duration > 0 else {
            withoutAnimation { collectionView.layoutIfNeeded() }
            completion?()
            return
        }
        UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseInOut, .allowUserInteraction]) {
            collectionView.layoutIfNeeded()
        } completion: { _ in
            completion?()
        }
    }

    func fitDocument() {
        guard let collectionView else { return }
        if abs(Double(collectionView.contentSize.height) - geometry.contentHeight) >= 0.5 {
            layout.invalidateLayout()
            withoutAnimation { collectionView.layoutIfNeeded() }
        }
    }

    func refreshCells(_ items: IndexSet?, turning: Bool) {
        guard let collectionView else { return }
        var replace: [IndexPath] = []
        for indexPath in collectionView.indexPathsForVisibleItems {
            let index = indexPath.item
            guard index < core.items.count, items?.contains(index) ?? true else { continue }
            let cell = collectionView.cellForItem(at: indexPath)
            switch core.items[index] {
            case .loadEarlier:
                (cell as? TranscriptLoadEarlierUICell)?.isLoading = isLoadingOlder
                continue
            case .bottom: continue
            case .row: break
            }
            switch core.kind(ofItem: index) {
            case .drawn(let layout), .waiting(.some(let layout)):
                if let cell = cell as? TranscriptDrawnUICell {
                    configure(cell, quiet: core.isQuiet(core.items[index].id))
                    cell.show(layout, expansion: core.expansion(of: layout))
                    core.spendQuiet(index, shown: layout)
                } else {
                    replace.append(indexPath)
                }
            case .waiting(.none):
                if !(cell is TranscriptPlaceholderUICell) { replace.append(indexPath) }
            case .hosted(let pending):
                if (cell as? TranscriptPendingQuestionUICell)?.card !== pendingCard(pending) { replace.append(indexPath) }
            }
        }
        guard !replace.isEmpty else { return }
        withoutAnimation { collectionView.reloadItems(at: replace) }
    }

    func perform(nextTurn work: @escaping @MainActor () -> Void) {
        let work = UncheckedWork(work)
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated { work.work() }
        }
    }

    func startFollowFrames() {
        guard followLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(followFrame(_:)))
        link.add(to: .main, forMode: .common)
        followLink = link
    }

    func stopFollowFrames() {
        followLink?.invalidate()
        followLink = nil
    }

    func noteGeometryChange(_ event: String) { placeHighlight() }
    func heightsChanged(animating: Bool) { placeHighlight() }
    func heightAnimationEnded(sameAgent: Bool) {
        if core.heightAnimationsRunning == 0 {
            for case let cell as TranscriptDrawnUICell in collectionView?.visibleCells ?? [] { cell.settleDrawing(animating: false) }
        }
        placeHighlight()
    }
    func positionChanged() {}
    func pruned(keeping ids: Set<String>) {}

    // MARK: Jump flash (#1085)

    func showHighlight(rowID: String) {
        removeHighlight()
        guard let collectionView else { return }
        let view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.backgroundColor = UIColor.tintColor.withAlphaComponent(0.18)
        view.layer.cornerRadius = 8
        view.layer.zPosition = 1  // above the cells, which the collection view adds later
        collectionView.addSubview(view)
        highlightView = view
        placeHighlight()
    }

    func fadeHighlight(over duration: Double) {
        guard let view = highlightView else { return }
        UIView.animate(withDuration: duration) { view.alpha = 0 }
    }

    func removeHighlight() {
        highlightView?.removeFromSuperview()
        highlightView = nil
    }

    /// Keeps the tint over its row (at the conversation column's width) as rows above change height.
    func placeHighlight() {
        guard let collectionView, let view = highlightView, let rowID = core.highlightedRowID,
              let index = core.indexByID[rowID], index < geometry.count else { return }
        let width = min(Double(collectionView.bounds.width), Double(ContentWidth.conversation))
        let rect = TranscriptGap.highlight(of: geometry.rect(ofItem: index, width: Double(collectionView.bounds.width)),
                                           gap: geometry.gap(ofItem: index))
        view.frame = CGRect(x: (collectionView.bounds.width - width) / 2, y: rect.minY, width: width, height: rect.height)
    }
}

/// A main-actor block handed through an API that takes a plain one (the run loop).
private struct UncheckedWork: @unchecked Sendable {
    let work: @MainActor () -> Void
    init(_ work: @escaping @MainActor () -> Void) { self.work = work }
}

/// A turn fold's change playing over its rows (`TranscriptFoldSlide`); touches go through it.
final class TranscriptFoldSlideView: UIView {
    let slide: TranscriptFoldSlide
    /// The open turn's picture, uncovered from the top; the closed one's, moving with that edge.
    private let uncovered = UIView(), closed: UIView
    private let covered: [UIView]

    init(_ slide: TranscriptFoldSlide, open: UIView, closed: UIView, covering covered: [UIView]) {
        self.slide = slide
        self.closed = closed
        self.covered = covered
        super.init(frame: slide.strip)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        clipsToBounds = true
        layer.zPosition = 1  // above the cells, which the collection view adds later
        uncovered.clipsToBounds = true
        uncovered.autoresizesSubviews = false
        uncovered.frame = slide.uncovered(ended: false)
        open.frame = CGRect(origin: .zero, size: slide.strip.size)
        closed.frame = slide.moved(ended: false)
        uncovered.addSubview(open)
        addSubview(uncovered)
        addSubview(closed)
        for view in covered { view.alpha = 0 }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// To the end, in the current animation block.
    func end() {
        uncovered.frame = slide.uncovered(ended: true)
        closed.frame = slide.moved(ended: true)
    }

    /// Gone, the rows showing again.
    func uncover() {
        for view in covered { view.alpha = 1 }
        removeFromSuperview()
    }
}

/// A picture of a removed row fading out over the content (#186); touches go through it.
final class TranscriptFadeGhost: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}
#endif
