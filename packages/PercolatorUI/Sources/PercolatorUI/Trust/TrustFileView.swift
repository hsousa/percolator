import PercolatorProtocol
import SwiftUI

/// An opened Claude project file in a trust review (#744): fetched when shown, then its change since approval or its
/// contents (`TrustFileBody`), in a capped scroll so the review's buttons stay in view.
public struct TrustFileView: View {
    private let load: @Sendable () async throws -> TrustFile
    private let file: String
    @State private var state: LoadState = .loading

    /// Tall enough for a settings file, short enough that the sheet's buttons stay on screen.
    static let maxHeight = 280.0

    enum LoadState: Equatable {
        case loading
        case loaded(TrustFileBody)
        case failed(String)
    }

    public init(file: String, load: @escaping @Sendable () async throws -> TrustFile) {
        self.file = file
        self.load = load
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            switch state {
            case .loading:
                ProgressView().controlSize(.small).accessibilityIdentifier("trust-file-loading-\(file)")
            case .failed(let message):
                Text(verbatim: message).foregroundStyle(.statusError).accessibilityIdentifier("trust-file-error-\(file)")
            case .loaded(let body):
                content(body.content)
                ForEach(body.notes, id: \.self) { note in
                    Text(verbatim: note).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        // No id of its own: with a single child SwiftUI puts a container's id on that child, replacing the body's
        // `trust-file-diff-`/`-contents-` id the UI test reads.
        .task(id: file) {
            do {
                let answer = try await load()
                // Off the main actor: a large file's diff takes a while.
                let body = await Task.detached { TrustFileBody(answer) }.value
                state = .loaded(body)
            } catch {
                state = .failed(ErrorMessage.text(for: error))
            }
        }
    }

    @ViewBuilder
    private func content(_ content: TrustFileBody.Content) -> some View {
        switch content {
        case .diff(let lines):
            CappedScroll(maxHeight: Self.maxHeight) { InlineDiffView(lines: lines) }
                .accessibilityIdentifier("trust-file-diff-\(file)")
        case .contents(let lines):
            CappedScroll(maxHeight: Self.maxHeight) {
                Text(verbatim: lines.joined(separator: "\n"))
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.m)
            }
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 10))
            .accessibilityIdentifier("trust-file-contents-\(file)")
        case .unshown(let reason):
            Text(verbatim: reason).foregroundStyle(.secondary).accessibilityIdentifier("trust-file-unshown-\(file)")
        }
    }
}
