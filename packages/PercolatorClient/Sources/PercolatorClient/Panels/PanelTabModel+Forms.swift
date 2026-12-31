import Foundation
import PercolatorProtocol

/// Which form: its id and its submit's action. Rows often share a form id (each row's `rename`); only the submit (its
/// `row`) tells them apart, and two forms equal in both are the same form to the program.
public struct PanelFormKey: Hashable, Sendable {
    public let id: String
    public let submit: PanelVerb?

    public init(_ form: PanelForm) {
        id = form.id
        submit = form.submit.action
    }

    /// The form a `PanelUserInput.submit` came from.
    init(id: String, submit: PanelVerb) {
        self.id = id
        self.submit = submit
    }
}

/// Where a form asks the person to look after a submit: its first field the program marked with an error.
public struct PanelFieldFocus: Equatable, Sendable {
    public let form: PanelFormKey
    public let field: String
    /// +1 per focus asked: the view moves focus on each change.
    public let request: Int
}

/// Forms (#1420, spec `docs/internals/panels.md` Form): values live here until a submit, keyed by form (`PanelFormKey`)
/// and field id, so a redraw keeps a typed value while its field stays. A submit is busy until it answers; the next newer
/// tree (or the end of the run it started) decides: a field with an error keeps the values and focuses it, a clean tree
/// (or the form gone) clears them and closes the sheet. A failed act or run keeps everything. Cancel clears to the tree's
/// values.
extension PanelTabModel {
    /// The field's value as shown: this client's edit, else the tree's. nil = empty.
    public func formValue(_ input: PanelInput, in form: PanelForm) -> JSONValue? {
        let value = formEdits[PanelFormKey(form)]?[input.id] ?? input.value
        return value == .null ? nil : value
    }

    /// The person changed a field (nil clears it).
    public func setFormValue(_ value: JSONValue?, for input: PanelInput, in form: PanelForm) {
        let key = PanelFormKey(form)
        guard !submitting.contains(key) else { return }
        formEdits[key, default: [:]][input.id] = value ?? .null
    }

    /// A field shows something else than the tree's value (an empty text or an off toggle is the same as none).
    func hasEdits(_ form: PanelForm) -> Bool {
        func filled(_ value: JSONValue?) -> JSONValue? {
            value == .null || value == .string("") || value == .bool(false) ? nil : value
        }
        return Self.inputs(of: form).contains { filled(formValue($0, in: form)) != filled($0.value) }
    }

    public func isSubmitting(_ form: PanelForm) -> Bool { submitting.contains(PanelFormKey(form)) }

    /// Submit is live when nothing is in flight, the button isn't disabled and every required field has a value.
    public func canSubmit(_ form: PanelForm) -> Bool {
        guard !isSubmitting(form), form.submit.disabled != true, form.submit.action != nil else { return false }
        return Self.inputs(of: form).allSatisfy { input in
            input.required != true || input.kind == .toggle || submitted(input, in: form) != nil
        }
    }

    /// Sends every known field's value (text kinds "" when empty, toggle false, date null) under the person's click.
    public func submit(_ form: PanelForm) {
        guard canSubmit(form), let verb = form.submit.action else { return }
        let key = PanelFormKey(form)
        var values: [String: JSONValue] = [:]
        for input in Self.inputs(of: form) {
            let empty: JSONValue = switch input.kind {
            case .toggle: .bool(false)
            case .date: .null
            case .text, .textarea, .picker, .segmented: .string("")
            }
            values[input.id] = submitted(input, in: form) ?? empty
        }
        submitting.insert(key)
        submitsAnswered[key] = nil
        let sentAt = view?.updatedAt
        send(.submit(form: form.id, action: verb, values: values), key: Self.formKey(form.id)) { [weak self] error in
            guard let self else { return }
            self.submitting.remove(key)
            if let error {
                self.actionError = Self.message(error)
            } else {
                self.submitsAnswered[key] = sentAt
                // The run's events can overtake this answer: settle against the tree already here.
                self.settleForms(runEnded: false)
            }
        }
    }

    /// Clears the form to the tree's values; a sheet closes. Ignored while its submit runs.
    public func cancel(_ form: PanelForm) {
        let key = PanelFormKey(form)
        guard !submitting.contains(key) else { return }
        formEdits[key] = nil
        if sheet.map(PanelFormKey.init) == key { sheet = nil }
    }

    func openSheet(_ form: PanelForm) {
        guard sheet == nil else { return }
        let key = PanelFormKey(form)
        formEdits[key] = nil
        submitsAnswered[key] = nil
        sheet = form
    }

    /// After a new view: answered submits settle, the sheet follows the tree's copy, edits of gone fields drop.
    func settleForms(runEnded: Bool) {
        guard let view else { return }
        let forms = tree.map(Self.forms(in:)) ?? [:]
        let sheetKey = sheet.map(PanelFormKey.init)
        if let sheetKey, let current = forms[sheetKey] { sheet = current }
        for (key, sentAt) in submitsAnswered where !view.running && (runEnded || view.updatedAt != sentAt) {
            submitsAnswered[key] = nil
            // The run failed and kept the tree it had: nothing was decided.
            guard view.updatedAt != sentAt else { continue }
            if let form = forms[key], let errored = Self.inputs(of: form).first(where: { $0.error != nil }) {
                fieldFocus = PanelFieldFocus(form: key, field: errored.id, request: (fieldFocus?.request ?? 0) + 1)
            } else {
                formEdits[key] = nil
                if sheetKey == key { sheet = nil }
            }
        }
        for (key, fields) in formEdits {
            guard let form = forms[key] ?? (sheetKey == key ? sheet : nil) ?? keptForm(key) else {
                if !submitting.contains(key) { formEdits[key] = nil }
                continue
            }
            let known = Set(Self.inputs(of: form).map(\.id))
            formEdits[key] = fields.filter { known.contains($0.key) }
        }
    }

    /// Whether the person stays although a click's answer opened a tab (#1695): its own form (`submitted`) came back with a field
    /// error, or another form is in front (a sheet's, the open detail's) with typed values or a submit under way.
    func formHoldsPerson(submitted: PanelFormKey?) -> Bool {
        // Settled by the tree its run printed, not one from before it (`submitsAnswered` still waits then).
        if let submitted, !submitsAnswered.keys.contains(submitted), let form = tree.map(Self.forms(in:))?[submitted],
           Self.inputs(of: form).contains(where: { $0.error != nil }) { return true }
        let detail = selection.count == 1 ? selection.first.flatMap(detailForm(of:)) : nil
        return [sheet, detail].compactMap(\.self).contains {
            PanelFormKey($0) != submitted && (hasEdits($0) || isSubmitting($0))
        }
    }

    // MARK: Helpers

    /// The form of a kept lazy detail (`PanelTabModel+Details`): still on screen while the tree leaves it out.
    private func keptForm(_ key: PanelFormKey) -> PanelForm? {
        guard case .form(let form)? = keptDetail?.node, PanelFormKey(form) == key else { return nil }
        return form
    }

    /// The value a submit sends for a field: what it shows, a date only when it reads as one. nil = empty.
    private func submitted(_ input: PanelInput, in form: PanelForm) -> JSONValue? {
        let value = formValue(input, in: form)
        switch input.kind {
        case .date: return PanelFormDates.date(value) == nil ? nil : value
        case .toggle: return value?.boolValue.map(JSONValue.bool)
        case .text, .textarea, .picker, .segmented:
            guard case .string(let text)? = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return input.required == true ? nil : value
            }
            return value
        }
    }

    public static func inputs(of form: PanelForm) -> [PanelInput] {
        form.fields.compactMap { if case .input(let input) = $0 { input } else { nil } }
    }

    /// Every form in a tree by key (inline nodes and the ones buttons open); the first of a key wins.
    static func forms(in tree: PanelTree) -> [PanelFormKey: PanelForm] {
        var forms: [PanelFormKey: PanelForm] = [:]
        func add(_ form: PanelForm) { if forms[PanelFormKey(form)] == nil { forms[PanelFormKey(form)] = form } }
        func visit(_ actions: [PanelAction]?) { for action in actions ?? [] { action.form.map(add) } }
        func visit(_ list: PanelList) {
            for header in list.header ?? [] { visit(header) }
            for row in list.allRows {
                visit(row.actions)
                visit(row.detail)
            }
        }
        func visit(_ node: PanelNode?) {
            switch node {
            case .form(let form)?: add(form)
            case .list(let list)?: visit(list)
            case .table(let table)?:
                visit(table.list)
                for row in table.list.allRows {
                    let cells = row.cells ?? [:]
                    visit(cells.keys.sorted().compactMap { cells[$0]?.action })
                }
            case .detail(let detail)?: visit(detail.actions)
            case .grid(let grid)?: for tile in grid.tiles { visit(tile.actions) }
            case .board(let board)?: for card in board.columns.flatMap(\.cards) {
                visit(card.actions)
                visit(card.detail)
            }
            case .empty(let empty)?: visit(empty.action.map { [$0] })
            default: break
            }
        }
        visit(tree.toolbarButtons)
        visit(tree.body)
        return forms
    }
}
