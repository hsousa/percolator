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
            .modifier(PanelClock())
            .onAppear { runner.claim(hostActions) }
            .onDisappear { runner.release() }
            .modifier(PanelWindowActivation(runner: runner))
            // In a background: the search coming or going (a new tree, a size class) never rebuilds the content.
            .background { Color.clear.modifier(PanelNavigationSearch(search: compactSearch, model: model)) }
            .modifier(PanelPaneBarChrome(enabled: chrome == .navigationBar, tree: shownTree, compact: isCompact, runner: runner, configure: hostActions?.configure))
            // A new tree without a multi-selection list leaves edit mode.
            .onChange(of: PanelPaneBarChrome.isMulti(shownTree)) { _, multi in
                if !multi, runner.selecting { runner.endSelecting() }
            }
            .modifier(PanelDialogs(runner: runner, inDetailSheet: false))
    }

    /// The toolbar items that draw in the panel (iPhone: the inline ones), nil for the full bar.
    private func compactInline(_ items: [PanelToolbarItem]) -> [Int]? {
        isCompact ? PanelToolbarFold.compact(items).inline : nil
    }

    @ViewBuilder private var content: some View {
        let state = PanelBodyState.of(phase: model.phase, view: model.view)
        if case .tree = state {
            treeContent(state)
        } else {
            // Without a tree there is no toolbar: the panel's refusals show at the top.
            VStack(spacing: 0) {
                NoticeStack(notices())
                treeContent(state).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func notices(runError: PanelRunError? = nil) -> [NoticeItem] {
        var items: [NoticeItem] = []
        if let runError { items.append(NoticeItem(PanelNotices.runFailed(runError, canRetry: retry != nil)) { _, _ in retry?() }) }
        return items + PanelNotices.refusals(of: model)
    }

    @ViewBuilder private func treeContent(_ state: PanelBodyState) -> some View {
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
                if let items = tree.toolbar, PanelToolbarFold.draws(items: items, compactInline: compactInline(items)) {
                    PanelToolbarView(items: items, runner: runner, selectedRows: selectedRows(tree), compactInline: compactInline(items))
                    Divider()
                }
                NoticeStack(notices(runError: banner))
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
        guard tree.body.rowList?.selection == .multi else { return nil }
        return model.selection.sorted()
    }
}

/// What the panel asks the person: an action's confirmation, a form in a sheet, which project to use, and whether a closing
/// detail's typed values may go. Two hosts, the panel and a detail's sheet (`inDetailSheet`): the one on top presents them.
struct PanelDialogs: ViewModifier {
    let runner: PanelActionRunner
    let inDetailSheet: Bool
    @Environment(\.panelHostActions) private var hostActions

    private var live: Bool { runner.detailSheetShown == inDetailSheet }

    private var addProject: (@MainActor @Sendable (String?) -> Void)? {
        guard let add = hostActions?.addProject else { return nil }
        let runner = runner
        return { clone in runner.outsideDetailSheet { add(clone) } }
    }

    func body(content: Content) -> some View {
        content
            .modifier(PanelProjectPickDialog(model: runner.model, live: live, addProject: addProject))
            .modifier(PanelFormSheet(runner: runner, live: live))
            .confirmationDialog(
                runner.pending?.confirm.title ?? "",
                isPresented: Binding(get: { live && runner.pending != nil }, set: { if !$0 { runner.pending = nil } }),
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
            .confirmationDialog(
                PanelText.discardTitle,
                isPresented: Binding(get: { live && runner.discarding != nil }, set: { if !$0 { runner.discarding = nil } }),
                titleVisibility: .visible, presenting: runner.discarding
            ) { asked in
                Button(PanelText.discard, role: .destructive) { runner.discard(asked) }
                Button(PanelText.keepEditing, role: .cancel) {}
            }
    }
}

/// The tree's body node.
struct PanelBody: View {
    let node: PanelNode
    let runner: PanelActionRunner

    var body: some View {
        switch node {
        case .list(let list): PanelListView(list: list, runner: runner)
        case .table(let table): PanelTableView(table: table, runner: runner)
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

/// The panel's notices under its toolbar: an act or state change the daemon refused, and a run that failed over a good
/// tree (its stderr tail on demand, Retry).
enum PanelNotices {
    @MainActor static func refusals(of model: PanelTabModel) -> [NoticeItem] {
        model.actionError.map { [NoticeItem(refused($0), dismiss: { model.dismissActionError() })] } ?? []
    }

    static func refused(_ message: String) -> Notice {
        Notice(.panelAction, .warning, title: message, titleLines: 2, isEvent: true, occurrence: message)
    }

    static func runFailed(_ error: PanelRunError, canRetry: Bool) -> Notice {
        let hasOutput = error.stderr?.isEmpty == false
        return Notice(
            .panelRun, .error, title: error.message, titleLines: 2,
            actions: canRetry ? [.init(id: PanelIDs.retry, title: String(localized: "Retry", bundle: #bundle))] : [],
            disclosure: hasOutput ? PanelRunErrorText.detail(error) : nil)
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
    let live: Bool
    /// Opens Add Project on the panel's host, on Clone filled in with an address (#1726).
    let addProject: (@MainActor @Sendable (_ clone: String?) -> Void)?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            model.projectPick.map(PanelPickText.title) ?? "",
            isPresented: Binding(get: { live && model.projectPick != nil }, set: { if !$0 { model.cancelPick() } }),
            titleVisibility: .visible,
            presenting: model.projectPick
        ) { pick in
            ForEach(model.choices(for: pick)) { project in
                Button(project.name) { model.pick(pick, project: project.id) }
            }
            if pick.projects.isEmpty, let addProject {
                if let remote = RemoteRequest(parsing: pick.remote) {
                    Button(String(localized: "Clone…", bundle: #bundle)) {
                        model.cancelPick()
                        addProject(remote.address)
                    }
                }
                Button(String(localized: "Add Project…", bundle: #bundle)) {
                    model.cancelPick()
                    addProject(nil)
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
