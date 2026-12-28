import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Diff tab (#1152): every changed file as a card in one vertical scroll, with a bar on top and a folder-tree
/// navigator beside (wide tab) or over (narrow, by hand) the cards. Read-only. Reads any `DiffSource` (the working tree's
/// shared `DiffSession` today); the window's review state (`DiffReviewState`) comes from the host.
public struct DiffSurfaceView: View {
    public struct Actions {
        /// Opens a changed file (session-relative path) in a Preview tab; nil: no Open button.
        public var openFile: ((String) -> Void)?
        /// Copies a changed file's path (the compact card menu, #441); nil: no Copy Path.
        public var copyPath: ((String) -> Void)?

        public init(openFile: ((String) -> Void)? = nil, copyPath: ((String) -> Void)? = nil) {
            self.openFile = openFile
            self.copyPath = copyPath
        }
    }

    /// The session's commits for the scope menu (#1154).
    public struct Scopes: Equatable {
        public var commits: [DiffCommit]
        public var truncated: Bool

        public init(commits: [DiffCommit], truncated: Bool) {
            self.commits = commits
            self.truncated = truncated
        }
    }

    let source: any DiffSource
    /// Nil: no scope menu (the host can't switch sources, or the session's commits aren't known yet).
    let scopes: Scopes?
    let actions: Actions
    let wantsFocus: Bool
    let onFocusGained: (() -> Void)?
    let layout: DiffSurfaceLayout
    /// ≡ and ⋯ go to the host's nav bar (iOS, #1264: published as `paneBar`); the pane keeps the scope menu and counts.
    let barInNavigation: Bool
    /// This view's own controls in the nav bar (another surface instance publishes another id).
    @State private var paneBarID = UUID()
    /// Used when the caller passes no `state` (previews, layout tests).
    @State private var ownState = DiffReviewState()
    private let externalState: Binding<DiffReviewState>?
    @State private var restore = FocusRestoreOnce()
    @State private var width: CGFloat = 0
    @State private var spy = DiffSpy()
    /// The compact navigator sheet is up.
    @State private var showsNavigatorSheet = false
    @FocusState private var cardsFocused: Bool
    @Environment(\.surfaceFocusRequest) private var focusRequest
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `state`: the window's review state for this session (its `scope` is what the menu picks; the host shows that
    /// scope's `source`); nil keeps it in the view. `layout`: `.compact` at an iPhone's width (#441).
    public init(
        source: any DiffSource, scopes: Scopes? = nil, state: Binding<DiffReviewState>? = nil, actions: Actions = Actions(),
        wantsFocus: Bool = false, onFocusGained: (() -> Void)? = nil, layout: DiffSurfaceLayout = .standard,
        barInNavigation: Bool = false
    ) {
        self.layout = layout
        self.barInNavigation = barInNavigation
        self.source = source
        self.scopes = scopes
        externalState = state
        self.actions = actions
        self.wantsFocus = wantsFocus
        self.onFocusGained = onFocusGained
    }

    public var body: some View {
        Group {
            switch source.phase {
            case .unavailable(let reason):
                VStack(spacing: 0) {
                    scopeBar
                    DiffUnavailable(title: "No Diff", symbol: "plusminus.circle", description: Text(verbatim: reason))
                        .accessibilityIdentifier("diff-unavailable")
                }
            case .loading where source.summary == nil:
                VStack(spacing: 0) {
                    scopeBar
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            default:
                content
            }
        }
        .onChange(of: scopes?.commits, initial: true) { _, commits in
            if let commits { state.wrappedValue.keepCommits(commits) }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-surface")
    }

    private var state: Binding<DiffReviewState> { externalState ?? $ownState }

    @ViewBuilder
    private var content: some View {
        let files = source.summary?.files ?? []
        if files.isEmpty {
            // The menu stays: an empty Uncommitted scope must be able to go back to the session's commits.
            VStack(spacing: 0) {
                scopeBar
                DiffUnavailable(title: "No Changes", symbol: "checkmark.circle", description: baseDescription)
                    .accessibilityIdentifier("diff-empty")
            }
        } else {
            let tree = DiffTree(files: files)
            let order = tree.filePaths
            let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            let nextNotViewed = { reveal(state.wrappedValue.nextNotViewed(after: spy.current, order: order, files: files)) }
            let mode = state.wrappedValue.navigatorMode(width: width, layout: layout)
            VStack(spacing: 0) {
                if layout == .compact || barInNavigation {
                    DiffCompactBar(
                        files: files, scopes: scopes, state: state, showsButtons: !barInNavigation,
                        onShowFiles: { showsNavigatorSheet = true }, onNextNotViewed: nextNotViewed
                    )
                } else {
                    DiffBar(files: files, base: source.summary?.base, scopes: scopes, state: state, width: width, onNextNotViewed: nextNotViewed)
                }
                Divider()
                // One structure for every mode: the cards keep their identity (and scroll position) when the navigator
                // comes, goes or switches between beside and over them.
                HStack(spacing: 0) {
                    if mode == .beside {
                        navigator(tree)
                        Divider()
                    }
                    cards(order: order, byPath: byPath)
                        // Under the overlay the cards' scroll view would answer the accessibility hit test (macOS 27),
                        // leaving the navigator's rows unreachable: the overlay is what is in front, alone.
                        .accessibilityHidden(mode == .overlay)
                        .overlay(alignment: .topLeading) {
                            if mode == .overlay {
                                navigator(tree)
                                    .background(.background)
                                    .shadow(radius: 8)
                                    .transition(.move(edge: .leading).combined(with: .opacity))
                            }
                        }
                }
            }
            .modifier(DiffPaneBarChrome(
                enabled: barInNavigation, id: paneBarID, layout: layout, files: files, state: state,
                navigatorShown: layout == .compact ? showsNavigatorSheet : mode != .hidden,
                onShowFiles: showFiles, onNextNotViewed: nextNotViewed))
            .onChange(of: files, initial: true) { _, current in
                state.wrappedValue.prune(keeping: current)
                spy.keep(Set(current.map(\.path)))
            }
            .sheet(isPresented: $showsNavigatorSheet) {
                DiffSpyReader(spy: spy) { current in
                    DiffNavigatorSheet(tree: tree, files: files, state: state, current: current) { path in
                        state.wrappedValue.pickInSheet(path)
                        showsNavigatorSheet = false
                    }
                }
            }
        }
    }

    /// ≡: the sheet at compact width, else the navigator beside or over the cards (as the Mac bar's toggle).
    private func showFiles() {
        if layout == .compact {
            showsNavigatorSheet = true
        } else {
            withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { state.wrappedValue.toggleNavigator(width: width) }
        }
    }

    private func navigator(_ tree: DiffTree) -> some View {
        DiffSpyReader(spy: spy) { current in
            navigator(tree, current: current)
        }
    }

    private func navigator(_ tree: DiffTree, current: String?) -> some View {
        DiffNavigatorView(
            tree: tree,
            collapsedFolders: state.collapsedFolders,
            current: current,
            isViewed: { state.wrappedValue.isViewed($0) },
            onPick: { path in
                reveal(path)
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { state.wrappedValue.didPickInNavigator(width: width) }
            },
            wantsFocus: false,
            onFocusGained: onFocusGained,
            onFocusRestored: nil
        )
        // At most the pane (#1358): over the cards of a side region at its 220 pt minimum a fixed width spilled out,
        // over the main column. Beside the cards the tab is ≥ `navigatorWidthThreshold`, so it gets the full width.
        .frame(minWidth: 0, maxWidth: DiffNavigatorView.width)
    }

    private func cards(order: [String], byPath: [String: DiffFileSummary]) -> some View {
        let ordered = order.compactMap { byPath[$0] }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(order, id: \.self) { path in
                        if let file = byPath[path] {
                            card(file, all: ordered)
                        }
                    }
                    if source.summary?.truncated == true {
                        Text("Showing the first files only.", bundle: .module)
                            .font(.caption).foregroundStyle(.secondary)
                            .padding(Spacing.m)
                            .accessibilityIdentifier("diff-truncated")
                    }
                }
                .padding(Spacing.s)
                .background(alignment: .topLeading) { DiffWheelRouter().frame(width: 0, height: 0) }
            }
            // `.edit`: takes key input (⌥↓/⌥↑) and focus on a click; the default only focuses by keyboard navigation.
            .focusable(interactions: .edit)
            .focused($cardsFocused)
            .focusEffectDisabled()
            .onChange(of: cardsFocused) { _, isFocused in
                if isFocused { onFocusGained?() }
            }
            .onChange(of: focusRequest) { cardsFocused = true }
            .task {
                if restore.isPending(wanted: wantsFocus) {
                    cardsFocused = true
                    restore.spend()
                }
            }
            .onKeyPress(keys: [.downArrow, .upArrow], phases: .down) { press in
                // Arrow keys also carry `.numericPad`/`.function`: compare only the keys a person holds.
                guard press.modifiers.intersection([.command, .control, .option, .shift]) == .option else { return .ignored }
                let step = press.key == .downArrow ? 1 : -1
                guard let next = DiffReviewState.neighbor(of: spy.current, in: order, offset: step) else { return .handled }
                reveal(next)
                return .handled
            }
            .onChange(of: state.wrappedValue.scrollTarget, initial: true) { scroll(proxy, order: order) }
            .onChange(of: order) { scroll(proxy, order: order) }
            .onChange(of: spy.layoutPasses) { resettle(proxy) }
            .accessibilityIdentifier("diff-cards")
        }
    }

    private func card(_ file: DiffFileSummary, all files: [DiffFileSummary]) -> some View {
        let review = state.wrappedValue
        let collapsed = review.isCollapsed(file)
        let radius = BaseTokens.cardCornerRadius
        return Section {
            VStack(spacing: 0) {
                if !collapsed {
                    DiffCardBody(source: source, summary: file, wrapLines: review.wrapLines)
                        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius))
                        .overlay {
                            UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius).strokeBorder(BaseTokens.hairline)
                        }
                        // The header's bottom edge is the line between them.
                        .padding(.top, -1)
                        .transition(.opacity)
                }
                // Where the card ends, for the card-on-screen highlight; then the gap to the next card.
                Color.clear.frame(height: 0)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).maxY } action: { spy.report(file.path, bottom: $0) }
                Color.clear.frame(height: Spacing.s)
            }
        } header: {
            DiffCardHeader(
                source: source,
                file: file,
                isCollapsed: collapsed,
                isViewed: review.isViewed(file),
                canExpand: review.canExpand(file),
                reason: DiffCollapseRule.reason(for: file),
                onToggle: { everyCard in
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) {
                        if everyCard {
                            state.wrappedValue.setAllCollapsed(!collapsed, files: files)
                        } else {
                            state.wrappedValue.toggleCollapsed(file)
                        }
                    }
                },
                onViewed: { viewed in
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { state.wrappedValue.setViewed(file, viewed) }
                },
                onOpen: actions.openFile.map { open in { open(file.path) } },
                onCopyPath: actions.copyPath.map { copy in { copy(file.path) } },
                layout: layout
            )
            .clipShape(Self.headerShape(radius: radius, collapsed: collapsed))
            .overlay { Self.headerShape(radius: radius, collapsed: collapsed).strokeBorder(BaseTokens.hairline) }
            // Pinned, the header sits over its own card's lines: outside its rounded corners they would show through.
            .background(.background)
        }
        .id(file.path)
    }

    /// A collapsed card is all header: rounded all round; an expanded one's header rounds only its top.
    private static func headerShape(radius: CGFloat, collapsed: Bool) -> UnevenRoundedRectangle {
        let bottom = collapsed ? radius : 0
        return UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: radius)
    }

    /// Asks the cards to bring `path` into view.
    private func reveal(_ path: String?) {
        guard let path else { return }
        state.wrappedValue.scrollTarget = path
    }

    /// Scrolls to the pending target once its card exists; a target among no changed files is dropped.
    private func scroll(_ proxy: ScrollViewProxy, order: [String]) {
        guard let target = state.wrappedValue.scrollTarget, source.summary != nil else { return }
        state.wrappedValue.scrollTarget = nil
        guard order.contains(target) else { return }
        // A jump, not an animation (an animated scroll only advances while the display runs). It places the target
        // from estimated heights of the cards it skips; they grow once laid out, so it aims again on the next few
        // layout passes (`settle`).
        proxy.scrollTo(target, anchor: .top)
        spy.settle(on: target, passes: Self.settlePasses)
    }

    /// How many layout passes after a jump re-aim at its target.
    static let settlePasses = 6

    /// A layout pass while settling: aim at the target again.
    private func resettle(_ proxy: ScrollViewProxy) {
        guard let target = spy.nextSettlePass() else { return }
        proxy.scrollTo(target, anchor: .top)
    }

    /// The scope menu alone, over a diff with no cards.
    @ViewBuilder
    private var scopeBar: some View {
        if let scopes {
            HStack {
                DiffScopeMenu(choice: state.scope, commits: scopes.commits, truncated: scopes.truncated, offersSession: state.wrappedValue.offersSession)
                Spacer(minLength: 0)
            }
            .font(.callout)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            Divider()
        }
    }

    private var baseDescription: Text? {
        source.summary?.base.map { Text("Compared with \($0).", bundle: .module) }
    }
}

/// The card on screen, from where each card ends (`DiffScrollSpy`). Frames change on every scroll step: only a new
/// answer wakes the views that read `current`.
@MainActor @Observable
final class DiffSpy {
    private(set) var current: String?
    /// Counts layout passes (card frames moving) only while a jump settles, so nothing else wakes on scrolling.
    private(set) var layoutPasses = 0
    @ObservationIgnored private var bottoms: [String: CGFloat] = [:]
    @ObservationIgnored private var settling: (target: String, left: Int)?

    func report(_ path: String, bottom: CGFloat) {
        bottoms[path] = bottom
        update()
        if settling != nil { layoutPasses &+= 1 }
    }

    /// A jump to `target` was made: the next `passes` layout passes aim at it again.
    func settle(on target: String, passes: Int) {
        settling = (target, passes)
    }

    /// The target to aim at on this layout pass; nil once settled.
    func nextSettlePass() -> String? {
        guard var pending = settling else { return nil }
        pending.left -= 1
        settling = pending.left > 0 ? pending : nil
        return pending.target
    }

    /// Forgets cards that left the diff.
    func keep(_ paths: Set<String>) {
        bottoms = bottoms.filter { paths.contains($0.key) }
        update()
    }

    private func update() {
        let next = DiffScrollSpy.current(bottoms.map { DiffScrollSpy.Card(path: $0.key, minY: $0.value, maxY: $0.value) }, top: 0)
        if next != current { current = next }
    }
}

/// Reads the card on screen in its own body: the surface's body must not, or every card scrolling past the top would
/// rebuild every card.
private struct DiffSpyReader<Content: View>: View {
    let spy: DiffSpy
    @ViewBuilder let content: (String?) -> Content

    var body: some View { content(spy.current) }
}

/// A focus restore that happens once per appearance of a surface: later rebuilds of its views (the cards vanishing when
/// the diff empties and coming back) must not take focus from whatever the person moved to meanwhile.
struct FocusRestoreOnce: Equatable {
    private(set) var spent = false

    /// Whether a view that wants focus should take it now.
    func isPending(wanted: Bool) -> Bool { wanted && !spent }

    mutating func spend() { spent = true }
}

/// Publishes the diff's ≡ and ⋯ for the host's nav bar (#1264), keyed by what they show.
private struct DiffPaneBarChrome: ViewModifier {
    let enabled: Bool
    let id: UUID
    let layout: DiffSurfaceLayout
    let files: [DiffFileSummary]
    let state: Binding<DiffReviewState>
    let navigatorShown: Bool
    let onShowFiles: () -> Void
    let onNextNotViewed: () -> Void

    func body(content: Content) -> some View {
        if enabled {
            let review = state.wrappedValue
            content.paneBar(id: id, key: DiffPaneBarKey(
                files: files, viewed: review.viewedCount(in: files), wrapLines: review.wrapLines,
                navigatorShown: navigatorShown, layout: layout
            )) {
                DiffPaneBar(files: files, state: state, navigatorShown: navigatorShown, onShowFiles: onShowFiles,
                            onNextNotViewed: onNextNotViewed)
            }
        } else {
            content
        }
    }
}
