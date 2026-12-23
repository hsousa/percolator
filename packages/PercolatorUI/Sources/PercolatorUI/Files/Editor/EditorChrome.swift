import SwiftUI

/// The strip at the bottom of every text preview (#1170): caret position, save state, line ending, encoding, then
/// `accessories` (the language pop-up and wrap toggle, #1172). What it says is `EditorPresentation.strip`.
public struct EditorStatusStrip<Accessories: View>: View {
    let strip: EditorPresentation.Strip
    let accessories: Accessories

    public init(strip: EditorPresentation.Strip, @ViewBuilder accessories: () -> Accessories = { EmptyView() }) {
        self.strip = strip
        self.accessories = accessories()
    }

    public var body: some View {
        HStack(spacing: Spacing.l) {
            if let position = strip.position {
                Text(verbatim: position).monospacedDigit().accessibilityIdentifier("preview-status-position")
            }
            if let save = strip.save {
                Text(verbatim: save.text)
                    .foregroundStyle(saveStyle)
                    .accessibilityIdentifier("preview-status-save")
            }
            Spacer(minLength: Spacing.m)
            Text(verbatim: strip.lineEnding).accessibilityIdentifier("preview-status-line-ending")
            Text(verbatim: strip.encoding).accessibilityIdentifier("preview-status-encoding")
            accessories
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("preview-status-strip")
    }

    private var saveStyle: AnyShapeStyle {
        if case .cantSave = strip.save { AnyShapeStyle(Color.statusWaiting) } else { AnyShapeStyle(.secondary) }
    }
}

/// The right end of a text preview's strip (#1172): the language pop-up ("Detected: …" disabled, then Plain Text and
/// every language, the current one checked), then the Wrap Lines toggle (highlighted while on).
public struct PreviewTextAccessories: View {
    let menu: PreviewLanguageMenu
    @Binding var wraps: Bool
    /// A pick: a canonical language, nil = Plain Text.
    let pick: (String?) -> Void

    public init(menu: PreviewLanguageMenu, wraps: Binding<Bool>, pick: @escaping (String?) -> Void) {
        self.menu = menu
        _wraps = wraps
        self.pick = pick
    }

    public var body: some View {
        Menu {
            Button(menu.detectedTitle) {}.disabled(true)
            Divider()
            ForEach(menu.items) { item in
                Toggle(isOn: Binding(get: { item.isCurrent }, set: { _ in pick(item.language) })) { Text(verbatim: item.title) }
                    .accessibilityIdentifier("preview-language-\(item.id)")
            }
        } label: {
            Text(verbatim: menu.title)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help(Text("Language", bundle: .module))
        .accessibilityLabel(Text("Language", bundle: .module))
        .accessibilityValue(Text(verbatim: menu.title))
        .accessibilityIdentifier("preview-language")
        Toggle(isOn: $wraps) {
            Label { Text("Wrap Lines", bundle: .module) } icon: { Image(systemName: "arrow.turn.down.left") }
        }
        .toggleStyle(.button)
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .help(Text("Wrap Lines", bundle: .module))
        .accessibilityLabel(Text("Wrap Lines", bundle: .module))
        .accessibilityIdentifier("preview-wrap")
    }
}

/// The notice under a preview's toolbar (#1170): why the file can't be edited, that it was deleted, or that it is outside
/// the workspace (with Edit Anyway), and Save a Copy… where it applies (#1175). What it says is `EditorPresentation.notice`.
struct EditorNotice: View {
    let notice: EditorPresentation.Notice?
    let scope: AnyHashable
    let editAnyway: () -> Void
    let saveCopy: () -> Void

    var body: some View {
        NoticeStack(
            notice.map { [NoticeItem($0.card) { action, _ in
                if action == EditorPresentation.Notice.editAnywayID { editAnyway() } else { saveCopy() }
            }] } ?? [],
            insets: Self.insets, scope: scope)
    }

    /// A divider follows.
    private static let insets = EdgeInsets(top: 0, leading: Spacing.m, bottom: Spacing.m, trailing: Spacing.m)
}

extension EditorPresentation.Notice {
    static let editAnywayID = "preview-edit-anyway"
    static let saveCopyID = "preview-save-copy"

    var card: Notice {
        var actions: [Notice.Action] = []
        if editAnyway { actions.append(.init(id: Self.editAnywayID, title: String(localized: "Edit Anyway", bundle: #bundle))) }
        if saveCopy { actions.append(.init(id: Self.saveCopyID, title: String(localized: "Save a Copy…", bundle: #bundle))) }
        return Notice(.preview, tint == .info ? .info : .warning, symbol: symbol, title: text, titleID: id, actions: actions)
    }
}
