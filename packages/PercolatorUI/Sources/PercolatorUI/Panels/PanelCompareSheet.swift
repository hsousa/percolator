import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Compare (#1430, `panel-compare`), Mac and iOS: what changed in the bundled panel since the host's copy was made, a card
/// per file, with Keep Mine (the copy stays, the notice goes until the next change) and Done.
public struct PanelCompareSheet: View {
    let model: PanelCompareModel
    let close: (_ kept: Bool) -> Void

    public init(model: PanelCompareModel, close: @escaping (_ kept: Bool) -> Void) {
        self.model = model
        self.close = close
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if let error = model.keepError {
                        Text(verbatim: error).foregroundStyle(.statusError).accessibilityIdentifier("panel-compare-error")
                    }
                    content
                }
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .topLeading) { DiffWheelRouter().frame(width: 0, height: 0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("panel-compare")
            .navigationTitle(loc("Changes in the bundled “\(model.panel)”"))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(loc("Keep Mine")) { Task { if await model.keepMine() { close(true) } } }
                        .disabled(model.comparison == nil || model.isKeeping)
                        .accessibilityIdentifier("panel-compare-keep")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(loc("Close")) { close(false) }.accessibilityIdentifier("panel-compare-close")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 720, minHeight: 360, idealHeight: 520)
        #endif
        .task { await model.load() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            Text(loc("Loading…")).foregroundStyle(.secondary)
        case .failed(let message):
            Text(verbatim: message).foregroundStyle(.secondary).accessibilityIdentifier("panel-compare-failure")
        case .loaded(let comparison):
            Text(loc("Your copy isn't changed. Copy over what you want by hand; Keep Mine hides this until the bundled panel changes again."))
                .foregroundStyle(.secondary)
            if comparison.files.isEmpty {
                Text(loc("The bundled panel hasn't changed.")).accessibilityIdentifier("panel-compare-empty")
            }
            ForEach(comparison.files) { PanelCompareCard(file: $0, version: comparison.version) }
        }
    }
}

private struct PanelCompareCard: View {
    let file: PanelFileChange
    let version: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Spacing.s) {
                FileStatusMark(DiffMarks.status(file.status), announces: true)
                Text(verbatim: file.path).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            }
            .font(.callout)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("panel-compare-file-\(file.path)")
            Rectangle().fill(BaseTokens.hairline).frame(height: 1).accessibilityHidden(true)
            if let note {
                Text(verbatim: note).font(.callout).foregroundStyle(.secondary).padding(Spacing.m)
            } else {
                DiffFileView(file: PanelComparePresentation.diffFile(file, version: version))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: BaseTokens.cardCornerRadius))
        .overlay { RoundedRectangle(cornerRadius: BaseTokens.cardCornerRadius).strokeBorder(BaseTokens.hairline) }
    }

    private var note: String? { PanelComparePresentation.note(file) }
}

/// How a bundled panel's changed file draws as a diff.
enum PanelComparePresentation {
    /// The Diff view's file: it belongs to no session, and its hash names the bundled version (highlights are kept by it).
    static func diffFile(_ file: PanelFileChange, version: String) -> DiffFile {
        DiffFile(
            sessionID: SessionID(host: HostID(rawValue: "panel"), local: "compare"), path: file.path, hash: "\(version)/\(file.path)",
            isBinary: file.isBinary, tooLarge: file.tooLarge, hunks: file.hunks)
    }

    /// Why a file shows no lines.
    static func note(_ file: PanelFileChange) -> String? {
        if file.isBinary { return loc("Binary file: no lines to compare.") }
        if file.tooLarge { return DiffCollapseReason.tooLarge.label }
        return nil
    }
}

private func loc(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
