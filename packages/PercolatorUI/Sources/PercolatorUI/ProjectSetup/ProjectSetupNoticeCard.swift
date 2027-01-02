import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The Overview's card when a project's setup is broken or may be out of date (#1731), a row of both apps' project page. Shown per
/// `DaemonStore.setupNotice`. Only an out-of-date one can be dismissed.
public struct ProjectSetupNoticeCard: View {
    private let notice: ProjectSetupNotice
    private let review: @MainActor () async -> Void
    private let dismiss: @MainActor (_ change: String) async -> Void
    /// Starting or dismissing: asked once.
    @State private var isBusy = false

    public init(
        notice: ProjectSetupNotice, review: @escaping @MainActor () async -> Void, dismiss: @escaping @MainActor (_ change: String) async -> Void
    ) {
        self.notice = notice
        self.review = review
        self.dismiss = dismiss
    }

    public var body: some View {
        let words = ProjectSetupNoticeWords(notice)
        HStack(alignment: .top, spacing: Spacing.m) {
            Image(systemName: words.isBroken ? "exclamationmark.triangle.fill" : "sparkles")
                .foregroundStyle(words.isBroken ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(verbatim: words.title)
                    .font(.headline)
                    .accessibilityIdentifier("project-setup-notice-title")
                Text(verbatim: words.detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("project-setup-notice-detail")
                button(words)
            }
            Spacer(minLength: 0)
            if case .outOfDate(let change) = notice {
                Button { run { await dismiss(change.id) } } label: {
                    Image(systemName: "xmark").contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(isBusy)
                .help(Text("Dismiss", bundle: #bundle))
                .accessibilityLabel(Text("Dismiss", bundle: #bundle))
                .accessibilityIdentifier("project-setup-notice-dismiss")
            }
        }
        .padding(.vertical, Spacing.s)
    }

    @ViewBuilder private func button(_ words: ProjectSetupNoticeWords) -> some View {
        let button = Button { run(review) } label: { Text(verbatim: words.action) }
            .disabled(isBusy)
            .accessibilityIdentifier("project-setup-review")
        if words.isBroken { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
    }

    private func run(_ action: @escaping @MainActor () async -> Void) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            await action()
            isBusy = false
        }
    }
}

/// What `ProjectSetupNoticeCard` says. Names come from the repository: shown as they are, never as markup.
struct ProjectSetupNoticeWords: Equatable {
    let isBroken: Bool
    let title: String
    let detail: String
    let action: String

    /// Most files named; the rest are counted.
    static let maxNamed = 3

    init(_ notice: ProjectSetupNotice) {
        switch notice {
        case .broken(let failure, let missing):
            isBroken = true
            title = failure == nil
                ? missing.count == 1 ? String(localized: "A file to copy is missing", bundle: #bundle) : String(localized: "Files to copy are missing", bundle: #bundle)
                : String(localized: "Worktree setup failed", bundle: #bundle)
            var sentences: [String] = []
            if let failure {
                sentences.append(String(
                    localized: "“\(failure.command)” ended with exit code \(String(failure.exitCode)) in “\(failure.session)”. New worktrees may not work until this is fixed.",
                    bundle: #bundle))
            }
            if missing.count == 1 {
                sentences.append(String(localized: "“\(missing[0])” is no longer in the project folder, so new worktrees don't get a copy.", bundle: #bundle))
            } else if !missing.isEmpty {
                sentences.append(String(
                    localized: "\(Self.list(missing.map { "“\($0)”" })) are no longer in the project folder, so new worktrees don't get a copy.", bundle: #bundle))
            }
            detail = sentences.joined(separator: " ")
            action = String(localized: "Fix Setup…", bundle: #bundle)
        case .outOfDate(let change):
            isBroken = false
            title = String(localized: "Setup may be out of date", bundle: #bundle)
            var sentences = change.files.prefix(Self.maxNamed).map(Self.sentence)
            let more = change.files.count - sentences.count
            if more > 0 {
                sentences.append(more == 1 ? String(localized: "1 more file changed.", bundle: #bundle) : String(localized: "\(more) more files changed.", bundle: #bundle))
            }
            detail = sentences.joined(separator: " ")
            action = String(localized: "Review Setup…", bundle: #bundle)
        }
    }

    private static func list(_ names: [String]) -> String {
        guard names.count > maxNamed else { return names.formatted(.list(type: .and)) }
        return (names.prefix(maxNamed) + [String(localized: "\(names.count - maxNamed) more", bundle: #bundle)]).formatted(.list(type: .and))
    }

    private static func sentence(_ file: ProjectSetupFileChange) -> String {
        switch file.kind {
        case .added: String(localized: "“\(file.path)” was added since this project was set up.", bundle: #bundle)
        case .removed: String(localized: "“\(file.path)” was removed since this project was set up.", bundle: #bundle)
        case .replaced:
            String(localized: "“\(file.path)” was replaced by “\(file.replacement ?? "")” since this project was set up.", bundle: #bundle)
        case .changed: String(localized: "“\(file.path)” changed since this project was set up.", bundle: #bundle)
        }
    }
}
