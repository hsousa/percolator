import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// What the project page's merge queue does; the host answers refusals in its own alert.
public struct MergeQueueActions {
    public var open: @MainActor (SessionID) -> Void
    public var log: @MainActor (MergeQueueLogRequest) -> Void
    public var remove: @MainActor (SessionLanding) -> Void
    public var pause: @MainActor () -> Void
    public var resume: @MainActor () -> Void
    /// Brings the project folder up to date; true: also while something runs there. Returns once it is done or refused.
    public var updateFolder: @MainActor (Bool) async -> Void

    public init(
        open: @escaping @MainActor (SessionID) -> Void, log: @escaping @MainActor (MergeQueueLogRequest) -> Void,
        remove: @escaping @MainActor (SessionLanding) -> Void, pause: @escaping @MainActor () -> Void,
        resume: @escaping @MainActor () -> Void, updateFolder: @escaping @MainActor (Bool) async -> Void
    ) {
        self.open = open
        self.log = log
        self.remove = remove
        self.pause = pause
        self.resume = resume
        self.updateFolder = updateFolder
    }
}

/// The merge queue as sections of a project's `Form` (#1592): why it stands still with Details and Resume, the entry being landed
/// and the waiting ones, the project folder while it is behind, then what landed or came back lately. Ids:
/// `merge-queue-pause|resume|paused|paused-log|empty`, `merge-queue-folder`, `merge-queue-folder-update`,
/// `merge-queue-entry-<session>`, `merge-queue-entry-menu-<session>`, `merge-queue-landed-<commit>`, `merge-queue-landed-menu-<commit>`,
/// `merge-queue-returned-<commit>`, `merge-queue-returned-menu-<commit>`.
public struct MergeQueueSections: View {
    let model: MergeQueueSectionModel
    let actions: MergeQueueActions
    @State private var showsOutput = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: MergeQueueSectionModel, actions: MergeQueueActions) {
        self.model = model
        self.actions = actions
    }

    public var body: some View {
        Section {
            if let pause = model.pause { banner(pause).transition(.opacity) }
            if model.entries.isEmpty {
                Text("Nothing is queued.", bundle: .module).foregroundStyle(.secondary)
                    .accessibilityIdentifier("merge-queue-empty")
            }
            ForEach(model.entries) { entry in row(entry).transition(.opacity) }
            if let folder = model.folder { MergeQueueFolderRow(folder: folder, update: actions.updateFolder).transition(.opacity) }
        } header: {
            HStack {
                Text("Merge Queue", bundle: .module)
                Spacer()
                if model.pause == nil {
                    Button { actions.pause() } label: { Text("Pause", bundle: .module) }
                        .controlSize(.small)
                        .accessibilityIdentifier("merge-queue-pause")
                }
            }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model)
        if !model.recent.isEmpty {
            Section {
                ForEach(model.recent) { recentRow($0) }
            } header: {
                Text("Recent", bundle: .module)
            }
        }
    }

    private func banner(_ pause: MergeQueueSectionModel.Pause) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            // The buttons go below the words where they don't fit beside them.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Spacing.m) {
                    words(pause).frame(idealWidth: Self.minWordsWidth, maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: Spacing.m) { pauseButtons(pause) }.fixedSize()
                }
                VStack(alignment: .leading, spacing: Spacing.m) {
                    words(pause)
                    PanelWrap(spacing: Spacing.m) { pauseButtons(pause) }
                }
            }
            if showsOutput, pause.log == nil, let output = pause.output {
                CappedScroll(maxHeight: NoticeMetrics.disclosureMaxHeight) {
                    Text(verbatim: output).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// The Mac wraps the words beside the buttons; on iOS the buttons go below words that need more than a line.
    fileprivate static var minWordsWidth: CGFloat? {
        #if os(iOS)
        nil
        #else
        NoticeMetrics.minTextWidth
        #endif
    }

    private func words(_ pause: MergeQueueSectionModel.Pause) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: pause.isProblem ? "exclamationmark.triangle.fill" : "pause.circle.fill")
                .foregroundStyle(pause.isProblem ? AnyShapeStyle(.statusWaiting) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: pause.title).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .accessibilityIdentifier("merge-queue-paused")
                    .id(pause.title)
                if let waiting = pause.waiting {
                    Text(verbatim: waiting).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .id(waiting)
                }
            }
        }
    }

    private func pauseButtons(_ pause: MergeQueueSectionModel.Pause) -> some View {
        Group {
            if let log = pause.log {
                Button { actions.log(log) } label: { Text("Details", bundle: .module) }
                    .accessibilityIdentifier("merge-queue-paused-log")
            } else if pause.output != nil {
                Button { withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { showsOutput.toggle() } } label: {
                    showsOutput ? Text("Hide Details", bundle: .module) : Text("Details", bundle: .module)
                }
                .accessibilityIdentifier("merge-queue-paused-details")
            }
            Button { actions.resume() } label: { Text("Resume", bundle: .module) }
                .accessibilityIdentifier("merge-queue-resume")
        }
        #if os(iOS)
        // A style of its own: a list row runs every plain button in it at any tap.
        .buttonStyle(.bordered)
        #endif
    }

    private func row(_ entry: MergeQueueSectionModel.Entry) -> some View {
        let landing = entry.landing
        return HStack(spacing: Spacing.m) {
            StatusGlyph(landing.glyph)
            NameAndFacts(name: entry.name) {
                TimelineView(LimitSchedule(isLimited: landing.isRunning)) { context in
                    let text = MergeQueueWords.entry(landing, now: context.date)
                    Text(verbatim: text).foregroundStyle(.secondary).monospacedDigit()
                        // A grouped Form's accessibility copy keeps the first value of an unkeyed text.
                        .id(text)
                        .accessibilityIdentifier("merge-queue-entry-\(entry.name)")
                }
            }
            menu(entry)
        }
    }

    private func menu(_ entry: MergeQueueSectionModel.Entry) -> some View {
        Menu {
            if entry.session != nil {
                Button { actions.open(entry.landing.sessionID) } label: { Text("Open Session", bundle: .module) }
            }
            if entry.landing.hasLog {
                Button {
                    actions.log(MergeQueueLogRequest(project: model.projectID, entry: entry.id, title: entry.name))
                } label: { Text("Details", bundle: .module) }
            }
            if entry.landing.canRemove {
                Button(role: .destructive) { actions.remove(entry.landing) } label: { Text("Remove from Queue", bundle: .module) }
            }
        } label: {
            RowMenuLabel()
        }
        .rowMenu(for: entry.name, id: "merge-queue-entry-menu-\(entry.name)")
    }

    private func recentRow(_ recent: MergeQueueSectionModel.Recent) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.m) {
                StatusGlyph(recent.failure == nil ? .done : .failed)
                NameAndFacts(name: recent.name) {
                    Text(verbatim: recent.commit).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        .accessibilityIdentifier("merge-queue-\(recent.failure == nil ? "landed" : "returned")-\(recent.commit)")
                    Text(recent.at, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                }
                if recent.session != nil || recent.log != nil {
                    Menu {
                        if recent.session != nil {
                            Button { actions.open(recent.sessionID) } label: { Text("Open Session", bundle: .module) }
                        }
                        if let log = recent.log {
                            Button { actions.log(log) } label: { Text("Details", bundle: .module) }
                        }
                    } label: {
                        RowMenuLabel()
                    }
                    .rowMenu(for: recent.name, id: "merge-queue-\(recent.failure == nil ? "landed" : "returned")-menu-\(recent.commit)")
                }
            }
            if let failure = recent.failure {
                Text(verbatim: failure).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = recent.notice {
                Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.callout).foregroundStyle(.statusWaiting)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The project folder behind its branch (#1605): how far, why, and Update, which asks first while something runs there.
private struct MergeQueueFolderRow: View {
    let folder: MergeQueueSectionModel.Folder
    let update: @MainActor (Bool) async -> Void
    @State private var isUpdating = false
    @State private var isConfirming = false

    var body: some View {
        // The button goes below the words where it doesn't fit beside them.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                words.frame(idealWidth: MergeQueueSections.minWordsWidth, maxWidth: .infinity, alignment: .leading)
                button.fixedSize()
            }
            VStack(alignment: .leading, spacing: Spacing.m) {
                words
                button
            }
        }
        .confirmationDialog(Text("Update the project folder now?", bundle: .module), isPresented: $isConfirming, titleVisibility: .visible) {
            Button { run(force: true) } label: { Text("Update Anyway", bundle: .module) }
            Button(role: .cancel) {} label: { Text("Cancel", bundle: .module) }
        } message: {
            Text("Something is still running there. Files it’s using may change.", bundle: .module)
        }
    }

    private var words: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: folder.isProblem ? "exclamationmark.triangle.fill" : "folder")
                .foregroundStyle(folder.isProblem ? AnyShapeStyle(.statusWaiting) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text(verbatim: folder.title).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("merge-queue-folder")
                    .id(folder.title)
                ForEach(folder.details, id: \.self) { detail in
                    Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var button: some View {
        if folder.isBehind {
            Button { folder.isInUse ? isConfirming = true : run(force: false) } label: {
                isUpdating ? Text("Updating…", bundle: .module) : Text("Update", bundle: .module)
            }
            .disabled(isUpdating)
            .accessibilityIdentifier("merge-queue-folder-update")
            #if os(iOS)
            // A style of its own: a list row runs every plain button in it at any tap.
            .buttonStyle(.bordered)
            #endif
        }
    }

    private func run(force: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        Task {
            await update(force)
            isUpdating = false
        }
    }
}

/// A row's session name with its facts trailing, or below it where they don't fit beside (a phone, large text).
private struct NameAndFacts<Facts: View>: View {
    let name: String
    @ViewBuilder let facts: Facts

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Spacing.m) {
                title.frame(idealWidth: Self.minNameWidth, maxWidth: .infinity, alignment: .leading)
                facts
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: Spacing.xs) {
                title.lineLimit(2)
                HStack(spacing: Spacing.m) { facts }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The Mac shortens a long name first; on a phone the facts go below it.
    private static var minNameWidth: CGFloat? {
        #if os(iOS)
        nil
        #else
        140
        #endif
    }

    private var title: some View { Text(verbatim: name).truncationMode(.middle) }
}

private struct RowMenuLabel: View {
    var body: some View {
        Image(systemName: "ellipsis").font(BarSymbol.font)
            #if os(iOS)
            .frame(minWidth: DiffSurfaceLayout.touchTarget, minHeight: DiffSurfaceLayout.touchTarget)
            #endif
            .contentShape(.rect)
    }
}

private extension View {
    /// A row's trailing menu, a bare ellipsis.
    func rowMenu(for name: String, id: String) -> some View {
        menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Actions for \(name)", bundle: .module))
            .accessibilityLabel(Text("Actions for \(name)", bundle: .module))
            .accessibilityIdentifier(id)
    }
}
