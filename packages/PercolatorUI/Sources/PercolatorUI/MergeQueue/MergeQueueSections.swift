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

    public init(
        open: @escaping @MainActor (SessionID) -> Void, log: @escaping @MainActor (MergeQueueLogRequest) -> Void,
        remove: @escaping @MainActor (SessionLanding) -> Void, pause: @escaping @MainActor () -> Void,
        resume: @escaping @MainActor () -> Void
    ) {
        self.open = open
        self.log = log
        self.remove = remove
        self.pause = pause
        self.resume = resume
    }
}

/// The merge queue as sections of a project's `Form` (#1592): why it stands still with Log and Resume, the entry being landed
/// and the waiting ones, then what landed lately. Ids: `merge-queue-pause|resume|paused|paused-log|empty`,
/// `merge-queue-entry-<session>`, `merge-queue-entry-menu-<session>`, `merge-queue-landed-<commit>`, `merge-queue-landed-menu-<commit>`.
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
        if !model.landed.isEmpty {
            Section {
                ForEach(model.landed) { landedRow($0) }
            } header: {
                Text("Recently Landed", bundle: .module)
            }
        }
    }

    private func banner(_ pause: MergeQueueSectionModel.Pause) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                Image(systemName: pause.isProblem ? "exclamationmark.triangle.fill" : "pause.circle.fill")
                    .foregroundStyle(pause.isProblem ? AnyShapeStyle(.statusWaiting) : AnyShapeStyle(.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: pause.title).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityIdentifier("merge-queue-paused")
                        .id(pause.title)
                    if let waiting = pause.waiting {
                        Text(verbatim: waiting).font(.callout).foregroundStyle(.secondary).id(waiting)
                    }
                }
                Spacer(minLength: Spacing.m)
                if let log = pause.log {
                    Button { actions.log(log) } label: { Text("Log", bundle: .module) }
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
            if showsOutput, pause.log == nil, let output = pause.output {
                CappedScroll(maxHeight: NoticeMetrics.disclosureMaxHeight) {
                    Text(verbatim: output).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func row(_ entry: MergeQueueSectionModel.Entry) -> some View {
        let landing = entry.landing
        return HStack(spacing: Spacing.m) {
            StatusGlyph(landing.glyph)
            Text(verbatim: entry.name).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Spacing.m)
            TimelineView(LimitSchedule(isLimited: landing.isRunning)) { context in
                let text = MergeQueueWords.entry(landing, now: context.date)
                Text(verbatim: text).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    // A grouped Form's accessibility copy keeps the first value of an unkeyed text.
                    .id(text)
                    .accessibilityIdentifier("merge-queue-entry-\(entry.name)")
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
                } label: { Text("Show Log", bundle: .module) }
            }
            if entry.landing.canRemove {
                Button(role: .destructive) { actions.remove(entry.landing) } label: { Text("Remove from Queue", bundle: .module) }
            }
        } label: {
            Image(systemName: "ellipsis").font(BarSymbol.font).contentShape(.rect)
        }
        .rowMenu(for: entry.name, id: "merge-queue-entry-menu-\(entry.name)")
    }

    private func landedRow(_ landed: MergeQueueSectionModel.Landed) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.m) {
                StatusGlyph(.done)
                Text(verbatim: landed.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: Spacing.m)
                Text(verbatim: landed.commit).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    .accessibilityIdentifier("merge-queue-landed-\(landed.commit)")
                Text(landed.at, format: .relative(presentation: .named)).foregroundStyle(.secondary)
                if let log = landed.log {
                    Menu {
                        Button { actions.log(log) } label: { Text("Show Log", bundle: .module) }
                    } label: {
                        Image(systemName: "ellipsis").font(BarSymbol.font).contentShape(.rect)
                    }
                    .rowMenu(for: landed.name, id: "merge-queue-landed-menu-\(landed.commit)")
                }
            }
            if let notice = landed.notice {
                Label { Text(verbatim: notice) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    .font(.callout).foregroundStyle(.statusWaiting)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
