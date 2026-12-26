import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Where a landing's details lead on a narrow screen, and a build everywhere the host pushes one (#1607).
public enum LandingRoute: Hashable, Sendable {
    case step(LandingSummary.Step.Kind)
    case commits
    case newCommits
    /// The build queue's job id.
    case build(String)
}

/// A landing's details (#1607): what is landing, its steps with the builds they ran, and the picked step's output beside
/// them; on a narrow screen a list whose rows push `LandingRoute`s. The host gives it its frame and the way out, runs
/// `model.follow()` (a pushed screen ends its list's own tasks) and, without `openBuild`, holds it in a `NavigationStack`.
/// Ids: `merge-queue-log`, `merge-queue-log-headline`, `merge-queue-log-commits`, `merge-queue-log-new-commits`,
/// `landing-step-<kind>`, `landing-build-<job>`, `merge-queue-log-empty`.
public struct MergeQueueLogView: View {
    /// Narrower, the steps and the output don't fit beside each other.
    static let minWideWidth: CGFloat = 600
    static let stepsWidth: CGFloat = 280

    @Bindable var model: MergeQueueLogModel
    /// Opens a build's window; nil: rows push `LandingRoute.build`.
    private let openBuild: (@MainActor (String) -> Void)?
    @State private var width: CGFloat?

    public init(model: MergeQueueLogModel, openBuild: (@MainActor (String) -> Void)? = nil) {
        self.model = model
        self.openBuild = openBuild
    }

    public var body: some View {
        Group {
            if let width { layout(isWide: width >= Self.minWideWidth) } else { Color.clear }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("merge-queue-log")
    }

    private func layout(isWide: Bool) -> some View {
        TimelineView(LimitSchedule(isLimited: LandingSteps.ticks(model.summary), interval: 1)) { context in
            let steps = model.steps(now: context.date)
            if isWide {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        LandingHeadline(model: model, now: context.date)
                        commitsLine
                    }
                    .padding(.horizontal, Spacing.s)
                    HStack(alignment: .top, spacing: Spacing.l) {
                        ScrollView { column(steps, now: context.date) }.frame(width: Self.stepsWidth)
                        Divider()
                        output(model.picked ?? steps.first, now: context.date)
                    }
                }
            } else {
                list(steps, now: context.date)
            }
        }
    }

    // MARK: Two columns

    private func column(_ steps: LandingSteps, now: Date) -> some View {
        let shown = model.picked ?? steps.first
        return VStack(alignment: .leading, spacing: Spacing.xxs) {
            ForEach(steps.rows) { row in
                Button { model.picked = row.kind } label: {
                    LandingStepLabel(row: row)
                        .padding(.horizontal, Spacing.m).padding(.vertical, Spacing.s)
                        .background(row.kind == shown ? AnyShapeStyle(.selection.opacity(0.35)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Spacing.s))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(row.kind == shown ? .isSelected : [])
                .modifier(LandingStepIdentity(row: row))
                builds(of: row.kind, now: now).padding(.leading, Spacing.xl).padding(.trailing, Spacing.m)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "1 commit · 2 new commits on main", each opening its titles.
    @ViewBuilder private var commitsLine: some View {
        if let summary = model.summary, summary.commitCount > 0 || (summary.newCommitCount ?? 0) > 0 {
            HStack(spacing: Spacing.l) {
                if summary.commitCount > 0 {
                    LandingCommitsButton(
                        title: LandingWords.commits(summary.commitCount), commits: summary.commits, count: summary.commitCount,
                        id: "merge-queue-log-commits")
                }
                if let count = summary.newCommitCount, count > 0 {
                    LandingCommitsButton(
                        title: LandingWords.newCommits(count, branch: summary.branch), commits: summary.newCommits, count: count,
                        id: "merge-queue-log-new-commits")
                }
            }
            .font(.callout)
        }
    }

    // MARK: One column

    private func list(_ steps: LandingSteps, now: Date) -> some View {
        List {
            Section { LandingHeadline(model: model, now: now) }
            Section {
                if steps.rows.isEmpty { LandingOutput(model: model, kind: nil, now: now) }
                ForEach(steps.rows) { row in
                    NavigationLink(value: LandingRoute.step(row.kind)) { LandingStepLabel(row: row) }
                        .modifier(LandingStepIdentity(row: row))
                    builds(of: row.kind, now: now)
                }
            }
            if let summary = model.summary {
                Section {
                    if summary.commitCount > 0 {
                        NavigationLink(value: LandingRoute.commits) {
                            LabeledContent { Text(summary.commitCount, format: .number) } label: { Text("Commits", bundle: .module) }
                        }
                        .accessibilityIdentifier("merge-queue-log-commits")
                    }
                    if let count = summary.newCommitCount, count > 0 {
                        NavigationLink(value: LandingRoute.newCommits) { Text(verbatim: LandingWords.newCommits(count, branch: summary.branch)) }
                            .accessibilityIdentifier("merge-queue-log-new-commits")
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func builds(of kind: LandingSummary.Step.Kind, now: Date) -> some View {
        ForEach(LandingSteps.builds(of: kind, in: model.summary, now: now)) { build in
            Group {
                if let openBuild {
                    Button { openBuild(build.id) } label: { LandingBuildLabel(build: build) }.buttonStyle(.plain)
                        .help(Text("Show this run's output and progress", bundle: .module))
                } else {
                    NavigationLink(value: LandingRoute.build(build.id)) { LandingBuildLabel(build: build) }
                }
            }
            .padding(.vertical, Spacing.xxs)
            .accessibilityLabel(Text(verbatim: build.accessibilityLabel))
            .accessibilityIdentifier("landing-build-\(build.id)")
        }
    }

    private func output(_ kind: LandingSummary.Step.Kind?, now: Date) -> some View {
        LandingOutput(model: model, kind: kind, now: now).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A pushed screen of a landing's details; the host shows `.build` itself.
public struct LandingRouteView: View {
    private let route: LandingRoute
    private let model: MergeQueueLogModel

    public init(route: LandingRoute, model: MergeQueueLogModel) {
        self.route = route
        self.model = model
    }

    public var body: some View {
        switch route {
        case .step(let kind):
            TimelineView(LimitSchedule(isLimited: LandingSteps.ticks(model.summary), interval: 1)) { context in
                LandingOutput(model: model, kind: kind, now: context.date).padding(.horizontal, Spacing.l)
            }
            .navigationTitle(Text(verbatim: LandingWords.step(kind)))
        case .commits:
            List { LandingCommitRows(commits: model.summary?.commits ?? [], count: model.summary?.commitCount ?? 0) }
                .navigationTitle(Text("Commits", bundle: .module))
        case .newCommits:
            List { LandingCommitRows(commits: model.summary?.newCommits ?? [], count: model.summary?.newCommitCount ?? 0) }
                .navigationTitle(Text(verbatim: LandingWords.newCommits(model.summary?.newCommitCount ?? 0, branch: model.summary?.branch)))
        case .build: EmptyView()
        }
    }
}

/// The session's name, where the landing stands, and what went wrong.
private struct LandingHeadline: View {
    let model: MergeQueueLogModel
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(verbatim: model.request.title).font(.headline).lineLimit(1).truncationMode(.middle)
            if let summary = model.summary {
                if let headline = LandingSteps.headline(summary, now: now) {
                    Text(verbatim: headline).foregroundStyle(.secondary).monospacedDigit()
                        .accessibilityIdentifier("merge-queue-log-headline")
                }
                if let problem = summary.notice ?? summary.failure?.message, !problem.isEmpty {
                    Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                        .foregroundStyle(.statusWaitingText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A step's row: state, name, time.
private struct LandingStepLabel: View {
    let row: LandingSteps.Row

    var body: some View {
        HStack(spacing: Spacing.m) {
            LandingMark(symbol: row.state.symbol, tint: tint)
            Text(verbatim: row.title).foregroundStyle(row.state == .pending ? .secondary : .primary)
            Spacer(minLength: Spacing.s)
            if let time = row.time { Text(verbatim: time).foregroundStyle(.secondary).monospacedDigit() }
        }
        .lineLimit(1)
        .contentShape(.rect)
    }

    private var tint: Color {
        switch row.state {
        case .passed: .statusSuccess
        case .failed: .statusError
        case .running, .skipped, .stopped, .pending, .unknown: .secondary
        }
    }
}

private struct LandingStepIdentity: ViewModifier {
    let row: LandingSteps.Row

    func body(content: Content) -> some View {
        content
            .accessibilityLabel(Text(verbatim: row.accessibilityLabel))
            .accessibilityIdentifier("landing-step-\(row.kind.rawValue)")
    }
}

private struct LandingBuildLabel: View {
    let build: LandingSteps.Build

    var body: some View {
        HStack(spacing: Spacing.m) {
            LandingMark(symbol: build.symbol, tint: build.isFailure ? .statusError : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: build.title).truncationMode(.middle)
                if let note = build.note { Text(verbatim: note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: Spacing.s)
            if let time = build.time { Text(verbatim: time).foregroundStyle(.secondary).monospacedDigit() }
        }
        .font(.callout)
        .lineLimit(1)
        .contentShape(.rect)
    }
}

/// A symbol, or a spinner while it runs.
private struct LandingMark: View {
    let symbol: String?
    let tint: Color

    var body: some View {
        Group {
            if let symbol { Image(systemName: symbol).foregroundStyle(tint) } else { ProgressView().controlSize(.mini) }
        }
        .frame(width: Spacing.xl)
        .accessibilityHidden(true)
    }
}

/// A count that opens its commits' titles.
private struct LandingCommitsButton: View {
    let title: String
    let commits: [LandingSummary.Commit]
    let count: Int
    let id: String
    @State private var isShown = false

    var body: some View {
        Button { isShown = true } label: {
            HStack(spacing: Spacing.xs) {
                Text(verbatim: title)
                Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityIdentifier(id)
        .popover(isPresented: $isShown, opening: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.s) { LandingCommitRows(commits: commits, count: count) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.l)
            }
            .frame(width: 440)
            .frame(maxHeight: 320)
        }
    }
}

private struct LandingCommitRows: View {
    let commits: [LandingSummary.Commit]
    let count: Int

    var body: some View {
        ForEach(commits) { commit in
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                Text(verbatim: LandingWords.short(commit.id)).font(.callout.monospaced()).foregroundStyle(.secondary)
                Text(verbatim: commit.title).fixedSize(horizontal: false, vertical: true)
            }
            .textSelection(.enabled)
        }
        if count > commits.count {
            Text(verbatim: LandingWords.more(count - commits.count)).foregroundStyle(.secondary)
        }
    }
}

/// One step's output, or why there is none.
private struct LandingOutput: View {
    let model: MergeQueueLogModel
    let kind: LandingSummary.Step.Kind?
    let now: Date

    var body: some View {
        let step = kind.flatMap { model.summary?.step($0) }
        let part = kind.flatMap(model.part)
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let step { facts(step) }
            if let part, step?.state != .skipped, !part.lines.isEmpty {
                if part.isCut {
                    Text("The beginning is left out.", bundle: .module).font(.caption).foregroundStyle(.secondary)
                }
                // Another step is another text: neither its lines nor its scroll position carry over.
                SlotOutputTextView(lines: part.lines, firstLineNumber: part.firstLineNumber, wraps: true).id(part.name)
            } else if let error = model.error {
                ContentUnavailableView { Label { Text(verbatim: error) } icon: { Image(systemName: "exclamationmark.triangle") } }
                    .emptyStateFill()
            } else if model.parts == nil, !model.isGone {
                DelayedProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label { Text(verbatim: LandingWords.noOutput(step, isGone: model.isGone, hasLog: part != nil, now: now)) } icon: { Image(systemName: "text.alignleft") }
                }
                .emptyStateFill()
                .accessibilityIdentifier("merge-queue-log-empty")
            }
        }
    }

    /// The command, and while it runs when it last printed something.
    @ViewBuilder private func facts(_ step: LandingSummary.Step) -> some View {
        let quiet = step.state == .running ? step.lastOutputAt.map { LandingWords.lastOutput($0, now: now) } : nil
        if step.command != nil || quiet != nil {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
                if let command = step.command {
                    Text(verbatim: command).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if let quiet { Text(verbatim: quiet).font(.callout).monospacedDigit().fixedSize() }
            }
            .foregroundStyle(.secondary)
        }
    }
}
