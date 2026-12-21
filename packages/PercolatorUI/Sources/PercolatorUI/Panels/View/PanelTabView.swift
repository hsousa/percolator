import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel tab's content (#1419, ADR 0050; spec `docs/internals/panels.md`): the toolbar and body of its last good tree,
/// a banner when the last run failed (stderr tail, Retry), "Approve to run" for a project panel waiting for approval,
/// a placeholder with Remove when the panel is gone or needs a newer Percolator. `onRemove` closes the tab (the host's
/// `layout.apply`); nil hides Remove.
public struct PanelTabView: View {
    let model: PanelTabModel
    let onRemove: (() -> Void)?
    let chrome: PanelChrome
    @State private var runner: PanelActionRunner
    @Environment(\.panelHostActions) private var hostActions
    @Environment(\.panelGeometry) private var geometry
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    public init(model: PanelTabModel, onRemove: (() -> Void)?, chrome: PanelChrome = .inline) {
        self.model = model
        self.onRemove = onRemove
        self.chrome = chrome
        _runner = State(initialValue: PanelActionRunner(model: model))
    }

    /// iPhone (spec "Toolbar"): the toolbar splits between the panel and the navigation bar. iPad draws it as the Mac.
    private var isCompact: Bool {
        #if os(iOS)
        chrome == .navigationBar && sizeClass == .compact
        #else
        false
        #endif
    }

    private var shownTree: PanelTree? {
        if case .tree(let tree, _) = PanelBodyState.of(phase: model.phase, view: model.view) { tree } else { nil }
    }

    private var compactSearch: PanelSearch? {
        guard isCompact, let items = shownTree?.toolbar, let index = PanelToolbarFold.compact(items).search,
              case .search(let search) = items[index] else { return nil }
        return search
    }

    public var body: some View {
        content
            .modifier(PanelProjectPickDialog(model: model, addProject: hostActions?.addProject))
            .onAppear { runner.claim(hostActions) }
            .onDisappear { runner.release() }
            .modifier(PanelWindowActivation(runner: runner))
            // In a background: the search coming or going (a new tree, a size class) never rebuilds the content.
            .background { Color.clear.modifier(PanelNavigationSearch(search: compactSearch, model: model)) }
            .modifier(PanelPaneBarChrome(enabled: chrome == .navigationBar, tree: shownTree, compact: isCompact, runner: runner))
            .modifier(PanelFormSheet(runner: runner))
            // A new tree without a multi-selection list leaves edit mode.
            .onChange(of: PanelPaneBarChrome.isMulti(shownTree)) { _, multi in
                if !multi, runner.selecting { runner.endSelecting() }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if let message = model.actionError {
                    PanelNotice(message: message) { model.dismissActionError() }
                }
            }
            .confirmationDialog(
                runner.pending?.confirm.title ?? "",
                isPresented: Binding(get: { runner.pending != nil }, set: { if !$0 { runner.pending = nil } }),
                titleVisibility: .visible,
                presenting: runner.pending
            ) { pending in
                Button(pending.confirm.button ?? pending.action.title, role: pending.confirm.isDestructive(for: pending.action) ? .destructive : nil) {
                    runner.confirm(pending)
                }
                Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) { runner.pending = nil }
            } message: { pending in
                if let message = pending.confirm.message { Text(message) }
            }
    }

    /// The toolbar items that draw in the panel (iPhone: the inline ones), nil for the full bar.
    private func compactInline(_ items: [PanelToolbarItem]) -> [Int]? {
        isCompact ? PanelToolbarFold.compact(items).inline : nil
    }

    private var content: some View {
        let state = PanelBodyState.of(phase: model.phase, view: model.view)
        let toolbarDrawn: Bool = if case .tree(let tree, _) = state {
            PanelRunIndicator.toolbarDrawn(items: tree.toolbar, compactInline: compactInline(tree.toolbar ?? []))
        } else {
            false
        }
        let place = PanelRunIndicator.place(showing: model.showsRunProgress, state: state, toolbarDrawn: toolbarDrawn)
        return stateContent(state, running: place == .toolbar)
            .overlay(alignment: .topTrailing) {
                if place == .corner { PanelRunSpinner().padding(geometry.toolbarPadding) }
            }
    }

    @ViewBuilder private func stateContent(_ state: PanelBodyState, running: Bool) -> some View {
        switch state {
        case .loading:
            PanelLoadingContent()
        case .unavailable(let message):
            PanelErrorContent(title: String(localized: "This panel is gone", bundle: #bundle), message: message, retry: nil)
        case .approval(let approval):
            PanelApprovalView(approval: approval, approve: model.approve)
        case .problem(let problem, let message):
            PanelProblemView(problem: problem, name: model.tab?.panel ?? "", message: message, onRemove: onRemove)
        case .failed(let error):
            PanelErrorContent(title: String(localized: "The panel failed", bundle: #bundle), message: PanelRunErrorText.detail(error),
                              retry: retry)
        case .tree(let tree, let banner):
            VStack(spacing: 0) {
                if let items = tree.toolbar, PanelRunIndicator.toolbarDrawn(items: items, compactInline: compactInline(items)) {
                    PanelToolbarView(items: items, runner: runner, selectedRows: selectedRows(tree), compactInline: compactInline(items),
                                     running: running)
                    Divider()
                }
                if let banner {
                    PanelRunErrorBanner(error: banner, retry: retry)
                }
                PanelBody(node: tree.body, runner: runner)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    /// Retry reruns the tab (`panel.refresh`); none from a daemon that doesn't know it.
    private var retry: (() -> Void)? {
        model.canRefresh ? { [model] in model.refresh() } : nil
    }

    /// Toolbar buttons of a multi-selection list act on its selection.
    private func selectedRows(_ tree: PanelTree) -> [String]? {
        guard case .list(let list) = tree.body, list.selection == .multi else { return nil }
        return model.selection.sorted()
    }
}

/// The tree's body node.
struct PanelBody: View {
    let node: PanelNode
    let runner: PanelActionRunner

    var body: some View {
        switch node {
        case .list(let list): PanelListView(list: list, runner: runner)
        case .detail: PanelDetailNode(node: node, runner: runner)
        case .empty, .loading, .error: PanelStateView(node: node, runner: runner)
        case .form(let form): PanelFormView(form: form, runner: runner, isBody: true)
        case .grid(let grid): PanelGridView(grid: grid, runner: runner)
        case .board: PanelBoardView(runner: runner)
        case .unknown: PanelUnknownPlaceholder()
        }
    }
}

/// A failed run's words: its message, then the exit status and stderr tail.
enum PanelRunErrorText {
    static func detail(_ error: PanelRunError) -> String {
        var parts = [error.message]
        if let code = error.exitCode { parts.append(String(localized: "Exit status \(code)", bundle: #bundle)) }
        if let stderr = error.stderr?.trimmingCharacters(in: .whitespacesAndNewlines), !stderr.isEmpty { parts.append(stderr) }
        return parts.joined(separator: "\n")
    }
}

/// The last run failed over a good tree: a banner with its message, the stderr tail on demand, Retry.
struct PanelRunErrorBanner: View {
    let error: PanelRunError
    let retry: (() -> Void)?
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusError).accessibilityHidden(true)
                Text(error.message).lineLimit(1).help(error.message)
                Spacer(minLength: 0)
                if error.stderr?.isEmpty == false {
                    Button(expanded ? String(localized: "Hide Details", bundle: #bundle) : String(localized: "Details", bundle: #bundle)) {
                        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { expanded.toggle() }
                    }
                    .buttonStyle(.borderless)
                }
                if let retry {
                    Button(String(localized: "Retry", bundle: #bundle), action: retry)
                        .accessibilityIdentifier(PanelIDs.retry)
                }
            }
            if expanded {
                CappedScroll(maxHeight: geometry.bannerDetailMaxHeight) {
                    Text(PanelRunErrorText.detail(error))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(geometry.toolbarPadding)
        .background(PanelTint.colors(role: .error, tint: nil).fill)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.banner)
    }
}

/// A notice over the panel: an act or state change the daemon refused.
struct PanelNotice: View {
    let message: String
    let dismiss: () -> Void
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(.statusWaiting).accessibilityHidden(true)
            Text(message).lineLimit(2).textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark").font(BarSymbol.font)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Dismiss", bundle: #bundle))
            .accessibilityLabel(String(localized: "Dismiss", bundle: #bundle))
        }
        .padding(geometry.toolbarPadding)
        .background(PanelTint.colors(role: .attention, tint: nil).fill)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("panel-notice")
    }
}

/// "Approve to run": a project panel runs only once the person approves its folder (ADR 0050).
struct PanelApprovalView: View {
    let approval: PanelApproval
    let approve: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(approval.panel, systemImage: "lock.shield")
        } description: {
            Text(approval.changed
                ? String(localized: "This project panel changed since you approved it. Review its folder, then approve it to run again.", bundle: #bundle)
                : String(localized: "This project's panel runs a program from its folder with your privileges. Review it, then approve it to run.", bundle: #bundle))
            Text(approval.path).font(.callout.monospaced()).textSelection(.enabled)
            if let lines = PanelCapabilityText.lines(approval.capabilities) {
                PanelCapabilityList(lines: lines)
            }
        } actions: {
            Button(String(localized: "Approve to Run", bundle: #bundle), action: approve)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier(PanelIDs.approve)
        }
        .emptyStateFill()
        .frame(maxWidth: ContentWidth.statePanel)
    }
}

/// What a panel's buttons can do (#1478), from its declared capabilities: under "Approve to run".
struct PanelCapabilityList: View {
    let lines: [PanelCapabilityText.Line]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(PanelCapabilityText.title).font(.callout.weight(.semibold))
            ForEach(lines) { line in
                Label { Text(verbatim: line.text).accessibilityIdentifier(line.id) } icon: { Image(systemName: "checkmark.circle") }
                    .font(.callout)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// The panel can't run at all: not in this session's scope, or it needs a newer Percolator. Never removed by itself.
struct PanelProblemView: View {
    let problem: PanelProblem
    let name: String
    let message: String
    let onRemove: (() -> Void)?

    var body: some View {
        ContentUnavailableView {
            switch problem {
            case .notFound: Label(String(localized: "Panel not found", bundle: #bundle), systemImage: "questionmark.folder")
            case .needsNewer: Label(String(localized: "Needs a newer Percolator", bundle: #bundle), systemImage: "questionmark.square.dashed")
            }
        } description: {
            switch problem {
            case .notFound: Text(String(localized: "There's no panel named \(name) here anymore.", bundle: #bundle))
            case .needsNewer: Text(message)
            }
        } actions: {
            if let onRemove {
                Button(String(localized: "Remove", bundle: #bundle), action: onRemove)
                    .accessibilityIdentifier(PanelIDs.remove)
            }
        }
        .emptyStateFill()
        .frame(maxWidth: ContentWidth.statePanel)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(problem == .notFound ? "panel-not-found" : "panel-needs-newer")
    }
}

/// A `session.create` whose remote matched several projects of the host, or none (#1424): the person picks one (the
/// matches, else every project), or for none adds one (#1411's Add Project) and clicks again. Cancel drops the click.
struct PanelProjectPickDialog: ViewModifier {
    let model: PanelTabModel
    let addProject: (@MainActor @Sendable () -> Void)?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            model.projectPick.map(PanelPickText.title) ?? "",
            isPresented: Binding(get: { model.projectPick != nil }, set: { if !$0 { model.cancelPick() } }),
            titleVisibility: .visible,
            presenting: model.projectPick
        ) { pick in
            ForEach(model.choices(for: pick)) { project in
                Button(project.name) { model.pick(pick, project: project.id) }
            }
            if pick.projects.isEmpty, let addProject {
                Button(String(localized: "Add Project…", bundle: #bundle)) {
                    model.cancelPick()
                    addProject()
                }
            }
            Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) { model.cancelPick() }
        } message: { pick in
            if let message = PanelPickText.message(pick, canAdd: addProject != nil) { Text(message) }
        }
    }
}

/// A window showing the tab becoming active claims its clicks' effects (copy, show): the person clicks in the window
/// they're in. Mac: the window appearing active; iOS: the scene becoming active.
struct PanelWindowActivation: ViewModifier {
    let runner: PanelActionRunner
    #if os(macOS)
    @Environment(\.appearsActive) private var active
    #else
    @Environment(\.scenePhase) private var phase
    private var active: Bool { phase == .active }
    #endif

    func body(content: Content) -> some View {
        content.onChange(of: active) { _, now in
            if now { runner.activated() }
        }
    }
}
