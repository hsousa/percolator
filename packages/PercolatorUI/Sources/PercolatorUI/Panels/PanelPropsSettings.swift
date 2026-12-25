import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The words of a panel's settings (ADR 0058, #1568).
enum PanelSettingsText {
    typealias Level = PanelSettingsPresentation.Level

    /// Who a change at `level` is for, and the file it goes to.
    static func audience(_ level: Level, scope: PanelSettingsPresentation.Scope, hasProjectFiles: Bool = true) -> String {
        switch level {
        case .user where !hasProjectFiles: loc("Only for you, in this project. Saved on this host.")
        case .user: loc("Only for you, in this project. Saved in .percolator.local.json.")
        case .shared: loc("For everyone who works on this project, once you commit it. Saved in .percolator.json.")
        case .host where scope == .host: loc("Saved in this host's settings.")
        case .host: loc("For every project on this host that doesn't set its own. Saved in this host's settings.")
        }
    }

    static var propsFooter: String {
        loc("Used by every tab of this panel that wasn't opened with its own. Kept as plain text: don't put secrets here.")
    }

    /// Under a prop whose value in the project's files isn't used yet.
    static func waiting(_ value: String) -> String {
        loc("Waiting for approval: the project sets \u{201C}\(value)\u{201D}. It isn't used until you trust the project's shared settings.")
    }

    /// Under a value something nearer replaces.
    static func overridden(by winner: PanelSettingsPresentation.Winner, _ value: String) -> String {
        switch winner {
        case .tab: loc("This tab was opened with its own value, \u{201C}\(value)\u{201D}.")
        case .level(.user): loc("Your own value, \u{201C}\(value)\u{201D}, is used instead.")
        case .level(let level): loc("The \(level.title) value, \u{201C}\(value)\u{201D}, is used instead.")
        }
    }
}

/// Under every setting (#1568): where its value comes from, with Reset while the edited level sets one, then the value that
/// waits for approval and the one used instead.
struct PanelSettingSource: View {
    let identifier: String
    let source: PanelSettingsPresentation.Level?
    var waiting: String?
    var overridden: (by: PanelSettingsPresentation.Winner, value: String)?
    let isSet: Bool
    let editable: Bool
    let reset: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: PanelSettingsPresentation.sourceTitle(source)).foregroundStyle(.secondary).accessibilityIdentifier("\(identifier)-source")
            Spacer()
            if isSet {
                Button(loc("Reset"), action: reset)
                    .buttonStyle(.borderless)
                    .disabled(!editable)
                    .accessibilityIdentifier("\(identifier)-reset")
            }
        }
        .font(.caption)
        if let waiting {
            Text(verbatim: PanelSettingsText.waiting(waiting)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                .accessibilityIdentifier("\(identifier)-waiting")
        }
        if let overridden {
            Text(verbatim: PanelSettingsText.overridden(by: overridden.by, overridden.value)).font(.caption).foregroundStyle(.secondary).lineLimit(4)
                .accessibilityIdentifier("\(identifier)-overridden")
        }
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

/// A panel's props as edited at one level (#1486, ADR 0055): every declared one, asked or silent
/// (`panel-settings-prop-<name>`), then the kept values runs ignore, each with Remove. Nothing for a panel without props
/// and from a daemon before 218.
struct PanelPropsSections: View {
    let info: PanelInfo
    let model: PanelSettingsModel
    let settings: PanelSettingsValues
    let level: PanelSettingsPresentation.Level
    /// The props of the tab the form was opened from.
    var tab: [String: JSONValue]?
    let editable: Bool
    let run: PanelSettingsRun
    @State private var choices: PanelPropChoicesModel

    init(
        info: PanelInfo, model: PanelSettingsModel, settings: PanelSettingsValues, level: PanelSettingsPresentation.Level,
        tab: [String: JSONValue]? = nil, editable: Bool, run: @escaping PanelSettingsRun
    ) {
        self.info = info
        self.model = model
        self.settings = settings
        self.level = level
        self.tab = tab
        self.editable = editable
        self.run = run
        _choices = State(initialValue: PanelPropChoicesModel(model: model))
    }

    /// What a row with choices asks its panel for them with.
    private struct Asked: Equatable {
        var info: PanelInfo
        var rows: [PanelSettingsPresentation.PropRow]
    }

    var body: some View {
        let rows = PanelSettingsPresentation.propRows(info, scope: model.scope, level: level, settings: settings, tab: tab)
        if !rows.isEmpty {
            Section {
                ForEach(rows) { row in
                    PanelPropEditor(
                        row: row, editable: editable, choices: choices.states[row.id], retry: { choices.retry(row.id) },
                        write: { [level] value, refused in
                            run("props.\(row.id)") { [model] in
                                do {
                                    try await model.setProp(info.name, row.id, value, at: level)
                                } catch {
                                    refused()
                                    throw error
                                }
                            }
                        })
                    // A panel changed to another kind of prop starts a new editor, as does another level: text left in a field
                    // goes to the level it was typed at.
                    .id("\(level.rawValue) \(row.id) \(row.prop.kind.rawValue)")
                    // From the row, so nothing runs before a form shows it; the model asks once for the same values.
                    .onChange(of: row.prop.choices == nil ? nil : Asked(info: info, rows: rows), initial: true) { old, asked in
                        // Also when the prop stops listing them: its old menu goes.
                        if old != nil || asked != nil { choices.update(info, rows: rows) }
                    }
                }
            } header: {
                Text(loc("Props"))
            } footer: {
                Text(verbatim: PanelSettingsText.propsFooter).accessibilityIdentifier("panel-settings-props-footer")
            }
        }
        let unused = PanelSettingsPresentation.unusedPropValues(info, scope: model.scope, level: level, settings: settings)
        if !unused.isEmpty {
            Section {
                ForEach(unused) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.name)
                            Text(verbatim: item.value).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        Spacer()
                        Button(loc("Remove")) { run("props.\(item.name)") { [model, level] in try await model.setProp(info.name, item.name, nil, at: level) } }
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

/// One prop edited as its kind, with where its value comes from and Reset while the edited level sets one. A picker or toggle
/// writes at once, as does a pick from the choices the panel's program lists (#1569); a text on Return, leaving the field or the
/// page; a textarea on leaving. Text that can't be the prop's value stays, unsent, with why.
struct PanelPropEditor: View {
    let row: PanelSettingsPresentation.PropRow
    let editable: Bool
    /// The choices the panel's program lists; nil: a plain field.
    let choices: PanelPropChoicesModel.State?
    let retry: @MainActor () -> Void
    /// Writes a value (nil = the default again); `refused` runs when the daemon refuses it.
    let write: @MainActor (_ value: JSONValue?, _ refused: @escaping @MainActor () -> Void) -> Void
    @State private var draft: PanelPropDraft
    @State private var id = UUID()
    /// Other… was chosen: any text can be typed.
    @State private var isTyping = false
    @FocusState private var focused: Bool
    @Environment(\.panelSettingsDrafts) private var drafts

    init(
        row: PanelSettingsPresentation.PropRow, editable: Bool, choices: PanelPropChoicesModel.State? = nil, retry: @escaping @MainActor () -> Void = {},
        write: @escaping @MainActor (_ value: JSONValue?, _ refused: @escaping @MainActor () -> Void) -> Void
    ) {
        self.row = row
        self.editable = editable
        self.choices = choices
        self.retry = retry
        self.write = write
        _draft = State(initialValue: PanelPropDraft(row))
    }

    private var identifier: String { "panel-settings-prop-\(row.id)" }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            control.disabled(!editable)
            choicesNote
            if let problem = draft.problem {
                Text(verbatim: problem).font(.caption).foregroundStyle(.statusError).accessibilityIdentifier("\(identifier)-problem")
            }
            if let help = row.prop.help {
                Text(verbatim: help).font(.caption).foregroundStyle(.secondary)
            }
            PanelSettingSource(
                identifier: identifier, source: row.source, waiting: row.waiting.map(shown),
                overridden: row.override.map { ($0.by, shown($0.value)) }, isSet: row.isSet, editable: editable, reset: reset)
        }
        .onChange(of: row.value) { _, value in draft.follow(value, isEditing: focused) }
        // The sheet's Done sends what is typed before it closes.
        .onChange(of: row, initial: true) { drafts?.add(id, text: { draft.draft.text }, commit: commit) }
        .onChange(of: draft.draft.isDirty) { _, dirty in drafts?.mark(id, unsaved: dirty) }
        .onDisappear { drafts?.remove(id) }
    }

    @ViewBuilder private var control: some View {
        switch row.prop.kind {
        case .text:
            if let options = listed, !isTyping { choicesPicker(options) } else { textField }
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

    /// The options to pick from: none yet while they load, nil where only the field helps.
    private var listed: [PanelOption]? {
        switch choices {
        case .loading: []
        case .loaded(let options): options
        case .failed, nil: nil
        }
    }

    private func shown(_ value: JSONValue) -> String { PanelPropChoicesText.title(of: PanelProp.text(of: value), in: listed ?? []) }

    private func choicesPicker(_ options: [PanelOption]) -> some View {
        let current = PanelProp.text(of: row.value)
        let selection = Binding(get: { PanelPropPick.value(current) }, set: { (pick: PanelPropPick) in
            switch pick {
            case .value(let value): if value != current { write(.string(value)) {} }
            case .other:
                isTyping = true
                focused = true
            }
        })
        return Picker(row.prop.title, selection: selection) {
            ForEach(PanelPropChoicesText.items(options, current: current), id: \.value) { option in
                Group {
                    if let symbol = option.symbol { Label(option.title, systemImage: symbol) } else { Text(verbatim: option.title) }
                }
                .tag(PanelPropPick.value(option.value))
            }
            Divider()
            Text(loc("Other…")).tag(PanelPropPick.other)
        }
        .accessibilityIdentifier(identifier)
    }

    /// Under the control: that the choices load, why they didn't (Retry), or the way back to them from typing.
    @ViewBuilder private var choicesNote: some View {
        switch choices {
        case .loading:
            HStack(spacing: Spacing.xs) {
                ProgressView().controlSize(.mini)
                Text(loc("Loading choices…"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("\(identifier)-choices-loading")
        case .failed(let failure):
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: PanelPropChoicesText.problem(failure)).foregroundStyle(.statusError).lineLimit(5).textSelection(.enabled)
                    .accessibilityIdentifier("\(identifier)-choices-problem")
                Spacer()
                Button(loc("Retry"), action: retry).buttonStyle(.borderless).accessibilityIdentifier("\(identifier)-choices-retry")
            }
            .font(.caption)
        case .loaded(let options):
            if isTyping {
                Button(loc("Show Choices")) { isTyping = false }
                    .buttonStyle(.borderless).font(.caption).accessibilityIdentifier("\(identifier)-choices-show")
            } else if options.isEmpty {
                Text(loc("The panel has no choices to offer.")).font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("\(identifier)-choices-none")
            }
        case nil: EmptyView()
        }
    }

    @ViewBuilder private var textField: some View {
        #if os(iOS)
        // iOS draws a field's title only while it is empty.
        LabeledContent { field.multilineTextAlignment(.trailing) } label: { Text(verbatim: row.prop.title) }
        #else
        field
        #endif
    }

    private var field: some View {
        TextField(row.prop.title, text: $draft.draft.text)
            .modifier(ExactText())
            .onSubmit(flush)
            .modifier(CommitsOnLeaving(focused: $focused, flush: flush))
            .accessibilityIdentifier(identifier)
    }

    private func flush() { _ = commit() }

    /// Sends what is typed; false when it can't be the prop's value.
    private func commit() -> Bool {
        guard editable else { return true }
        var next = draft
        let sent = next.commit(row)
        draft = next
        if let sent { write(sent.value) { draft.refused(sent) } }
        return next.problem == nil
    }

    private func reset() {
        let sent = draft.reset(row)
        write(sent.value) { draft.refused(sent) }
    }
}

/// What the menu of a prop with choices picks: a value, or typing one.
private enum PanelPropPick: Hashable {
    case value(String)
    case other
}

/// The words and entries of a prop whose choices the panel's program lists (#1569).
enum PanelPropChoicesText {
    /// The menu's entries: a value in force that isn't listed comes first, as it is.
    static func items(_ options: [PanelOption], current: String) -> [PanelOption] {
        if options.contains(where: { $0.value == current }) { return options }
        return [PanelOption(value: current, title: title(of: current, in: []))] + options
    }

    static func title(of value: String, in options: [PanelOption]) -> String {
        options.first { $0.value == value }?.title ?? (value.isEmpty ? loc("Not set") : value)
    }

    static func problem(_ failure: PanelPropChoicesModel.Failure) -> String {
        switch failure {
        case .needsApproval: return loc("This panel changed. Approve it in its tab, then try again.")
        case .request(let error): return loc("Couldn't load the choices. \(ErrorMessage.text(for: error))")
        case .run(let error):
            let stderr = error.stderr?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return stderr.isEmpty ? loc("Couldn't load the choices. \(error.message)") : loc("Couldn't load the choices. \(error.message): \(stderr)")
        }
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
