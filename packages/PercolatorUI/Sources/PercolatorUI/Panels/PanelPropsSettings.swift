import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Who a page's changes are for: a project page's are the person's, in the project's `.percolator.local.json` (ADR 0058).
enum PanelSettingsText {
    static func audience(_ scope: PanelSettingsPresentation.Scope, hasProjectFiles: Bool = true) -> String {
        switch scope {
        case .host: loc("Saved in this host's settings.")
        case .project where !hasProjectFiles, .hostPanel where !hasProjectFiles: loc("Only for you, in this project. Saved on this host.")
        case .project, .hostPanel:
            loc("Only for you, in this project. Saved in .percolator.local.json. To set a value for everyone, put it in .percolator.json and commit it.")
        }
    }

    static func propsFooter(_ scope: PanelSettingsPresentation.Scope, hasProjectFiles: Bool = true) -> String {
        loc("Used by every tab of this panel that wasn't opened with its own. \(audience(scope, hasProjectFiles: hasProjectFiles)) Kept as plain text: don't put secrets here.")
    }

    static func refreshFooter(_ scope: PanelSettingsPresentation.Scope, hasProjectFiles: Bool = true) -> String {
        switch scope {
        case .host, .project: loc("\(audience(scope, hasProjectFiles: hasProjectFiles)) Default follows the panel's own panel.json.")
        case .hostPanel: loc("\(audience(scope, hasProjectFiles: hasProjectFiles)) This Mac's follows the panel's page in the host's settings.")
        }
    }

    /// Under a prop whose value in the project's files isn't used yet.
    static func waiting(_ value: JSONValue) -> String {
        loc("The project sets \u{201C}\(PanelProp.text(of: value))\u{201D}. It isn't used until you trust the project's shared settings.")
    }
}

/// What a panel prop's field says when its text can't be the prop's value.
enum PanelPropText {
    static func problem(_ prop: PanelProp) -> String {
        switch prop.defaultValue {
        case .number: loc("Enter a number.")
        case .bool: loc("Enter true or false.")
        case .array: loc("Enter a JSON list.")
        case .object: loc("Enter a JSON object.")
        default: loc("This isn't a value it takes.")
        }
    }
}

/// A panel's props on its Settings page (#1486, ADR 0055): every declared one, asked or silent
/// (`panel-settings-prop-<name>`), then the kept values runs ignore, each with Remove. Nothing for a panel without props
/// and from a daemon before 218.
struct PanelPropsSections: View {
    let info: PanelInfo
    let model: PanelSettingsModel
    let settings: PanelSettingsValues
    let editable: Bool
    let run: PanelSettingsRun

    var body: some View {
        let rows = PanelSettingsPresentation.propRows(info, scope: model.scope, settings: settings)
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    PanelPropEditor(row: row, editable: editable) { value, refused in
                        run { [model] in
                            do {
                                try await model.setProp(info.name, row.id, value)
                            } catch {
                                refused()
                                throw error
                            }
                        }
                    }
                    // A panel changed to another kind of prop starts a new editor.
                    .id("\(row.id) \(row.prop.kind.rawValue)")
                }
            } header: {
                Text(loc("Props"))
            } footer: {
                Text(verbatim: PanelSettingsText.propsFooter(model.scope, hasProjectFiles: settings.hasProjectFiles)).accessibilityIdentifier("panel-settings-props-footer")
            }
        }
        let unused = PanelSettingsPresentation.unusedPropValues(info, scope: model.scope, settings: settings)
        if !unused.isEmpty {
            Section {
                ForEach(unused) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.name)
                            Text(verbatim: item.value).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button(loc("Remove")) { run { [model] in try await model.setProp(info.name, item.name, nil) } }
                            .disabled(!editable)
                            .accessibilityIdentifier("panel-settings-prop-remove-\(item.name)")
                    }
                }
            } header: {
                Text(loc("Unused values"))
            } footer: {
                Text(loc("The panel no longer has these props, or they take something else now. They are ignored."))
            }
        }
    }
}

/// One prop edited as its kind, with Reset to Default (or to the next layer's value, in a project) while a value is
/// set. A picker or toggle writes at once; a text on Return, leaving the field or the page; a textarea on leaving. Text that
/// can't be the prop's value stays, unsent, with why.
struct PanelPropEditor: View {
    let row: PanelSettingsPresentation.PropRow
    let editable: Bool
    /// Writes a value (nil = the default again); `refused` runs when the daemon refuses it.
    let write: @MainActor (_ value: JSONValue?, _ refused: @escaping @MainActor () -> Void) -> Void
    @State private var draft: PanelPropDraft
    @FocusState private var focused: Bool

    init(
        row: PanelSettingsPresentation.PropRow, editable: Bool,
        write: @escaping @MainActor (_ value: JSONValue?, _ refused: @escaping @MainActor () -> Void) -> Void
    ) {
        self.row = row
        self.editable = editable
        self.write = write
        _draft = State(initialValue: PanelPropDraft(row))
    }

    private var identifier: String { "panel-settings-prop-\(row.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            control.disabled(!editable)
            if let problem = draft.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.statusError).accessibilityIdentifier("\(identifier)-problem")
            }
            if let help = row.prop.help {
                Text(verbatim: help).font(.caption).foregroundStyle(.secondary)
            }
            if let waiting = row.waiting {
                Text(verbatim: PanelSettingsText.waiting(waiting)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                    .accessibilityIdentifier("\(identifier)-waiting")
            }
            if row.isSet {
                Button(loc("Reset to \(row.inheritedName)"), action: reset)
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .disabled(!editable)
                    .accessibilityIdentifier("\(identifier)-reset")
            }
        }
        .onChange(of: row.value) { _, value in draft.follow(value, isEditing: focused) }
    }

    @ViewBuilder private var control: some View {
        switch row.prop.kind {
        case .text:
            #if os(iOS)
            // iOS draws a field's title only while it is empty.
            LabeledContent { field.multilineTextAlignment(.trailing) } label: { Text(verbatim: row.prop.title) }
            #else
            field
            #endif
        case .textarea:
            Text(verbatim: row.prop.title)
            TextEditor(text: $draft.draft.text)
                .font(.body)
                .frame(minHeight: 72, maxHeight: 200)
                .modifier(ExactText())
                .modifier(CommitsOnLeaving(focused: $focused, flush: flush))
                .accessibilityLabel(Text(verbatim: row.prop.title))
                .accessibilityIdentifier(identifier)
        case .picker:
            Picker(row.prop.title, selection: Binding(get: { row.value.stringValue ?? "" }, set: { write(.string($0)) {} })) {
                ForEach(row.prop.options ?? [], id: \.value) { Text(verbatim: $0.title).tag($0.value) }
            }
            .accessibilityIdentifier(identifier)
        case .toggle:
            Toggle(row.prop.title, isOn: Binding(get: { row.value.boolValue ?? false }, set: { write(.bool($0)) {} }))
                .accessibilityIdentifier(identifier)
        }
    }

    private var field: some View {
        TextField(row.prop.title, text: $draft.draft.text)
            .modifier(ExactText())
            .onSubmit(flush)
            .modifier(CommitsOnLeaving(focused: $focused, flush: flush))
            .accessibilityIdentifier(identifier)
    }

    private func flush() {
        guard editable, let sent = draft.commit(row) else { return }
        write(sent.value) { draft.refused(sent) }
    }

    private func reset() {
        let sent = draft.reset(row)
        write(sent.value) { draft.refused(sent) }
    }
}

/// A prop's typed text against its value in force: what is sent, and what stays after a refusal.
struct PanelPropDraft: Equatable {
    /// A write on its way: its value (nil = the default again), the text it left in the field and the one before it.
    struct Sent: Equatable {
        var value: JSONValue?
        var text: String
        var kept: String
        var isReset: Bool
    }

    var draft: TextDraft
    /// Why the text can't be the prop's value; it stays, unsent.
    private(set) var problem: String?

    init(_ row: PanelSettingsPresentation.PropRow) { draft = TextDraft(PanelProp.text(of: row.value)) }

    /// The typed text's write; nil when it says nothing new or can't be the prop's value.
    mutating func commit(_ row: PanelSettingsPresentation.PropRow) -> Sent? {
        problem = nil
        guard let text = draft.committable else { return nil }
        guard let value = row.prop.parse(text) else {
            problem = PanelPropText.problem(row.prop)
            return nil
        }
        // `null` can't be stored: where the host has a value, that is what the prop goes back to and shows (#1516).
        if value == .null, row.inherited != .null { return reset(row) }
        draft.markCommitted()
        // `null` typed back for a null default is that default.
        return Sent(value: value == .null ? nil : value, text: text, kept: PanelProp.text(of: row.value), isReset: false)
    }

    /// The value it goes back to shows at once: the old text would otherwise be sent again on leaving the field.
    mutating func reset(_ row: PanelSettingsPresentation.PropRow) -> Sent {
        let text = PanelProp.text(of: row.inherited)
        draft = TextDraft(text)
        problem = nil
        return Sent(value: nil, text: text, kept: PanelProp.text(of: row.value), isReset: true)
    }

    /// The daemon refused `sent`: typed text stays and can be sent again, a reset shows the kept value again. Text typed
    /// since is left alone.
    mutating func refused(_ sent: Sent) {
        guard draft.text == sent.text else { return }
        if sent.isReset { draft = TextDraft(sent.kept) } else { draft.markRefused(keeping: sent.kept) }
    }

    mutating func follow(_ value: JSONValue, isEditing: Bool) {
        draft.reseed(to: PanelProp.text(of: value), isEditing: isEditing)
        if !draft.isDirty { problem = nil }
    }
}

/// Text saved as typed: no keyboard capitals or corrections (iOS).
struct ExactText: ViewModifier {
    var isExact = true

    func body(content: Content) -> some View {
        #if os(iOS)
        content.textInputAutocapitalization(isExact ? .never : nil).autocorrectionDisabled(isExact)
        #else
        content
        #endif
    }
}

/// Runs `flush` when the field loses focus or goes away.
private struct CommitsOnLeaving: ViewModifier {
    let focused: FocusState<Bool>.Binding
    let flush: () -> Void

    func body(content: Content) -> some View {
        content
            .focused(focused)
            .onChange(of: focused.wrappedValue) { _, now in if !now { flush() } }
            .onDisappear(perform: flush)
    }
}

private func loc(_ key: String.LocalizationValue) -> String { String(localized: key, bundle: #bundle) }
