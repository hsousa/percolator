import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A binary image's card body (#1153): Before and After side by side (one side for an added or deleted file), each with
/// its dimensions and size, or why it can't show. Asked for as the card nears the screen, again when its hash changes.
struct DiffImageCard: View {
    let source: any DiffSource
    let summary: DiffFileSummary

    @State private var states: [DiffBlobSide: DiffBlobPresentation.SideState] = [:]
    /// Each side's picture, decoded once as it loads (never per body).
    @State private var images: [DiffBlobSide: PlatformImage] = [:]

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.m) {
            ForEach(DiffBlobPresentation.sides(for: summary.status), id: \.self) { side in
                pane(side, state: states[side] ?? .loading)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: DiffBlobLoadKey(source: source, summary: summary)) { await load() }
    }

    private func pane(_ side: DiffBlobSide, state: DiffBlobPresentation.SideState) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            Text(verbatim: DiffBlobPresentation.title(side))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            picture(side, state: state)
                .frame(maxWidth: .infinity, minHeight: 80, maxHeight: 280)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            Text(verbatim: DiffBlobPresentation.caption(state))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .accessibilityIdentifier("diff-image-caption-\(side.rawValue)-\(summary.path)")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("diff-image-\(side.rawValue)-\(summary.path)")
    }

    @ViewBuilder
    private func picture(_ side: DiffBlobSide, state: DiffBlobPresentation.SideState) -> some View {
        switch state {
        case .loading:
            ProgressView().controlSize(.small)
        case .image:
            if let image = images[side] {
                Image(platformImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .padding(Spacing.xs)
                    .accessibilityLabel(Text(verbatim: DiffBlobPresentation.title(side)))
            } else {
                placeholder("photo.badge.exclamationmark")
            }
        case .tooLarge, .notImage, .failed:
            placeholder("photo.badge.exclamationmark")
        case .missing:
            placeholder("minus.circle")
        }
    }

    private func placeholder(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title2)
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func load() async {
        states = [:]
        images = [:]
        for side in DiffBlobPresentation.sides(for: summary.status) {
            let state: DiffBlobPresentation.SideState
            do {
                state = DiffBlobPresentation.state(for: try await source.blob(summary.path, side: side, sizeOnly: false))
            } catch is CancellationError {
                return
            } catch {
                state = .failed(ErrorMessage.text(for: error))
            }
            guard !Task.isCancelled else { return }
            if case let .image(data, _, _, _) = state { images[side] = PlatformImage.decoded(data) }
            states[side] = state
        }
    }
}

/// A non-image binary's size change in its header (#1153): `1 KB → 3 KB`, `New · 3 KB`; "binary" until both sizes are in.
struct DiffBinarySize: View {
    let source: any DiffSource
    let summary: DiffFileSummary

    @State private var change: String?

    var body: some View {
        Text(verbatim: change ?? String(localized: "binary", bundle: #bundle))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .accessibilityIdentifier("diff-card-size-\(summary.path)")
            .task(id: DiffBlobLoadKey(source: source, summary: summary)) { await load() }
    }

    private func load() async {
        var sizes: [DiffBlobSide: Int64] = [:]
        for side in DiffBlobPresentation.sides(for: summary.status) {
            // A failed read keeps "binary" (`sizeChange(for:)` waits for every side): the row has nowhere to say why.
            guard let blob = try? await source.blob(summary.path, side: side, sizeOnly: true) else { continue }
            sizes[side] = blob.size
        }
        guard !Task.isCancelled else { return }
        change = DiffBlobPresentation.sizeChange(for: summary.status, sizes: sizes)
    }
}

/// When a blob view loads again: the file changed (path, hash) or the source came back live (a read that failed while
/// it was reconnecting is retried; the session's cache answers the rest at once).
struct DiffBlobLoadKey: Hashable {
    let path: String
    let hash: String
    let live: Bool

    @MainActor init(source: any DiffSource, summary: DiffFileSummary) {
        path = summary.path
        hash = summary.hash
        live = source.phase == .live
    }
}
