import PercolatorClient
import PercolatorProtocol
import SwiftUI

extension EnvironmentValues {
    /// Set over a panel's Markdown: its remote images draw (ADR 0071). Nil: they are links.
    @Entry var panelImageRunner: PanelActionRunner?
}

/// A remote image of a panel's Markdown (#1663, ADR 0071) on its own line, at its paragraph's indent; a link where images don't
/// load (an older daemon).
struct PanelRemoteImage: View {
    let image: MarkdownRemoteImage
    @Environment(\.panelImageRunner) private var runner
    @ScaledMetric(relativeTo: .body) private var bodySize = TranscriptType.defaultBodySize

    var body: some View {
        if let runner, runner.model.showsImages {
            let scale = ProseRows.scale(bodySize: bodySize)
            PanelImagePlace(image: image, entry: runner.model.imageEntry(image.url), runner: runner)
                // Another address in the same place is another image.
                .id(image.url)
                .padding(.leading, image.leading * scale)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    if let bar = image.quoteBar {
                        Rectangle().fill(.secondary.opacity(0.5)).frame(width: AgentMarkdown.quoteBarWidth).padding(.leading, bar * scale)
                    }
                }
        } else {
            ProseRows(rows: [ProseRow(image.text, leading: image.leading, quoteBar: image.quoteBar)])
        }
    }
}

/// The image, or the box that stands for it: waiting for the person, loading, failed or refused.
private struct PanelImagePlace: View {
    let image: MarkdownRemoteImage
    let entry: PanelImageEntry
    let runner: PanelActionRunner
    @State private var id = UUID()
    @State private var isVisible = false

    var body: some View {
        let model = runner.model
        let shown = model.shownImage(entry)
        let size = PanelImageSize.shown(width: image.width, height: image.height, pixels: entry.pixelSize)
        Group {
            if case .loaded(let data) = shown {
                PanelLoadedImage(image: image, entry: entry, data: data, isVisible: isVisible, size: size, runner: runner)
            } else {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    PanelImageBox(entry: entry, shown: shown, size: size, runner: runner)
                    if let alt = image.alt {
                        Text(alt).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible in
            isVisible = visible
            model.setImage(entry, visible: visible, in: id)
        }
        .onDisappear {
            isVisible = false
            model.setImage(entry, visible: false, in: id)
        }
    }
}

/// The box: symbol or spinner, where the image is from (a link to it), why it isn't here, and what the person can do.
private struct PanelImageBox: View {
    let entry: PanelImageEntry
    let shown: PanelTabModel.ShownImage
    let size: CGSize?
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        PanelImageBoxLayout(size: size) {
            VStack(spacing: Spacing.s) {
                if shown == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "photo").font(.title2).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                if case .failed = shown { Text(PanelImageText.failed) }
                ProseText(prose: source)
                if let reason = PanelImageText.reason(shown) {
                    Text(reason).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                button
            }
            .multilineTextAlignment(.center)
            .padding(Spacing.l)
        }
        .background(.quinary, in: RoundedRectangle(cornerRadius: geometry.cardCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.imagePlace(entry.url))
    }

    /// "Image from host", the host linked to the image.
    private var source: AttributedString {
        var host = AttributedString(entry.host ?? entry.url.host(percentEncoded: true) ?? entry.url.absoluteString)
        host.link = entry.url
        return AttributedString(localized: "Image from \(host)", bundle: #bundle)
    }

    @ViewBuilder private var button: some View {
        switch shown {
        case .notAllowed(let host):
            Button { runner.model.allowImageHost(host) } label: {
                Text(PanelImageText.allow(host)).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(runner.model.isAllowingImageHost(host))
            .accessibilityIdentifier(PanelIDs.allowImages(host))
        case .failed:
            Button(PanelImageText.tryAgain) { runner.model.retryImage(entry) }.accessibilityIdentifier(PanelIDs.retryImage(entry.url))
        case .loading, .loaded, .refused: EmptyView()
        }
    }
}

/// Lays the box's content centred in the room the image will take, never in less than the content needs.
struct PanelImageBoxLayout: Layout {
    /// Room for an image that says nothing of its size, and the least a box is wide: its button and lines fit.
    static let width = 360.0
    /// The image's size in a wide column; nil: unknown.
    let size: CGSize?

    func room(column: Double) -> CGSize {
        let image = size.map { PanelImageSize.fitted($0, column: column) } ?? .zero
        return CGSize(width: max(image.width, min(Self.width, column)), height: image.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let room = room(column: proposal.width ?? Self.width)
        let content = subviews.map { $0.sizeThatFits(ProposedViewSize(width: room.width, height: nil)).height }.max() ?? 0
        return CGSize(width: room.width, height: max(room.height, content))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}
