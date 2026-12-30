import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// A panel form (#1420, spec "Form"): a body, a row's detail, a list header's inline add, or a sheet a button opened.
/// Values live in `PanelTabModel` until submit; ↵ submits from a one-line field, ⌘↵ from anywhere in the focused form
/// (or a sheet), Esc cancels (in a detail it closes the detail). While a
/// submit runs the fields are disabled and submit shows progress; the first field the program marks with an error takes
/// focus after the answer.
struct PanelFormView: View {
    let form: PanelForm
    let runner: PanelActionRunner
    var layout: PanelFormRules.Layout = .grouped
    /// Shown in a sheet: Cancel is always offered (it closes the sheet).
    var inSheet = false
    /// A row's or card's detail: Esc closes the detail (`PanelDetailHost`, which asks before typed values go), never Cancel.
    var inDetail = false
    /// The panel's body: takes the keyboard when the panel is asked to (#1502).
    var isBody = false
    @FocusState private var focus: String?
    @Environment(\.surfaceFocusRequest) private var focusRequest
    @State private var confirming = false
    @Environment(\.panelGeometry) private var geometry

    private var model: PanelTabModel { runner.model }

    var body: some View {
        Group {
            switch layout {
            case .inline: inline
            case .grouped: grouped
            }
        }
        .disabled(model.isSubmitting(form))
        .onChange(of: model.fieldFocus) { _, request in
            guard let request, request.form == PanelFormKey(form) else { return }
            focus = request.field
        }
        .onChange(of: focusRequest) {
            if isBody, focus == nil { focus = PanelFormRules.firstTypedField(form) }
        }
        .onChange(of: focus) { _, field in
            // List keys (Space) leave a focused field's typing alone.
            if field != nil {
                model.editingForm = PanelFormKey(form)
            } else if model.editingForm == PanelFormKey(form) {
                model.editingForm = nil
            }
        }
        // A redraw with another submit changes the key under the focused field.
        .onChange(of: PanelFormKey(form)) { old, new in
            if model.editingForm == old { model.editingForm = new }
        }
        .onDisappear {
            if model.editingForm == PanelFormKey(form) { model.editingForm = nil }
        }
        .confirmationDialog(form.submit.confirm?.title ?? "", isPresented: $confirming, titleVisibility: .visible) {
            Button(form.submit.confirm?.button ?? form.submit.title, role: form.submit.confirm?.isDestructive(for: form.submit) == true ? .destructive : nil) {
                runner.submit(form)
            }
            Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) {}
        } message: {
            if let message = form.submit.confirm?.message { Text(message) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.form(form.id))
    }

    private var grouped: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    ForEach(Array(form.fields.enumerated()), id: \.offset) { _, field in fieldView(field) }
                } header: {
                    if let title = form.title { Text(title).font(.headline) }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(inSheet ? .automatic : .hidden)
            buttons.padding([.horizontal, .bottom], geometry.detailPadding)
        }
        .frame(maxWidth: geometry.formMaxWidth, alignment: .leading)
        .frame(maxWidth: .infinity, maxHeight: inSheet ? nil : .infinity, alignment: .topLeading)
    }

    private var inline: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            ForEach(Array(form.fields.enumerated()), id: \.offset) { _, field in fieldView(field) }
            buttons
        }
    }

    @ViewBuilder private func fieldView(_ field: PanelFormField) -> some View {
        switch field {
        case .input(let input):
            VStack(alignment: .leading, spacing: Spacing.xs) {
                control(input)
                    .disabled(input.disabled == true)
                    .accessibilityLabel(PanelFormRules.accessibilityLabel(input))
                    .accessibilityHint(input.error ?? "")
                    .accessibilityIdentifier(PanelIDs.field(input.id))
                if let error = input.error {
                    Text(error).font(.footnote).foregroundStyle(.statusError)
                }
                if let help = input.help {
                    Text(help).font(.footnote).foregroundStyle(.secondary)
                }
            }
        case .unknown:
            PanelUnknownPlaceholder()
        }
    }

    @ViewBuilder private func control(_ input: PanelInput) -> some View {
        let label = PanelFormRules.label(input)
        switch input.kind {
        case .text:
            TextField(label, text: text(input), prompt: input.placeholder.map { Text($0) })
                .focused($focus, equals: input.id)
                .onSubmit { submit() }
                .modifier(PanelFieldErrorBorder(error: input.error != nil, radius: geometry.fieldCornerRadius))
        case .textarea:
            TextField(label, text: text(input), prompt: input.placeholder.map { Text($0) }, axis: .vertical)
                .lineLimit(1...6)
                .focused($focus, equals: input.id)
                .modifier(PanelFieldErrorBorder(error: input.error != nil, radius: geometry.fieldCornerRadius))
        case .picker:
            Picker(label, selection: text(input)) { options(input) }
                .pickerStyle(.menu)
        case .segmented:
            Picker(label, selection: text(input)) { options(input) }
                .pickerStyle(.segmented)
        case .toggle:
            Toggle(label, isOn: Binding(
                get: { model.formValue(input, in: form)?.boolValue ?? false },
                set: { model.setFormValue(.bool($0), for: input, in: form) }))
        case .date:
            dateControl(input, label: label)
        }
    }

    @ViewBuilder private func options(_ input: PanelInput) -> some View {
        ForEach(input.options ?? [], id: \.value) { option in
            if let symbol = option.symbol {
                Label(option.title, systemImage: symbol).tag(option.value)
            } else {
                Text(option.title).tag(option.value)
            }
        }
    }

    @ViewBuilder private func dateControl(_ input: PanelInput, label: String) -> some View {
        let time = input.time == true
        if let date = PanelFormDates.date(model.formValue(input, in: form)) {
            HStack(spacing: Spacing.s) {
                DatePicker(label, selection: Binding(
                    get: { date },
                    set: { model.setFormValue(PanelFormDates.value($0, time: time), for: input, in: form) }),
                           displayedComponents: time ? [.date, .hourAndMinute] : [.date])
                if input.required != true {
                    let clear = String(localized: "Clear \(input.label)", bundle: #bundle)
                    Button {
                        model.setFormValue(nil, for: input, in: form)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(clear)
                    .accessibilityLabel(clear)
                    .accessibilityIdentifier(PanelIDs.clearField(input.id))
                }
            }
        } else {
            LabeledContent(label) {
                Button(input.placeholder ?? String(localized: "Add Date", bundle: #bundle)) {
                    model.setFormValue(PanelFormDates.value(Date(), time: time), for: input, in: form)
                }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: Spacing.m) {
            if layout == .grouped { Spacer(minLength: 0) }
            if inSheet || form.cancel != nil {
                Button(form.cancel?.title ?? String(localized: "Cancel", bundle: #bundle)) { model.cancel(form) }
                    .keyboardShortcut(shortcutsLive && !inDetail ? KeyboardShortcut.cancelAction : nil)
                    .accessibilityIdentifier(PanelIDs.cancel)
            }
            Button(role: form.submit.style == .destructive ? .destructive : nil) {
                submit()
            } label: {
                HStack(spacing: Spacing.xs) {
                    if model.isSubmitting(form) {
                        ProgressView().controlSize(.small)
                    } else if submitFailure != nil {
                        PanelActFailureMark()
                    } else if let symbol = form.submit.symbol {
                        Image(systemName: symbol)
                    }
                    Text(form.submit.title).lineLimit(1)
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(shortcutsLive ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .disabled(!model.canSubmit(form))
            .help(submitFailure ?? form.submit.title)
            .accessibilityValue(submitFailure ?? "")
            .accessibilityIdentifier(PanelIDs.submit)
        }
    }

    /// ⌘↵ and Esc are window-wide: only a sheet's form, or the form holding focus, takes them (a list's inline add and a
    /// row's detail form can both be on screen).
    private var shortcutsLive: Bool { inSheet || focus != nil }

    /// Another client's failed submit of this form (#1424; this client's own shows its errors in the form).
    private var submitFailure: String? {
        model.isSubmitting(form) ? nil : model.actFailure(PanelIDs.form(form.id)).map { PanelText.actFailed(form.submit.title, $0) }
    }

    private func submit() {
        guard model.canSubmit(form) else { return }
        if form.submit.confirm != nil {
            confirming = true
        } else {
            runner.submit(form)
        }
    }

    private func text(_ input: PanelInput) -> Binding<String> {
        Binding(
            get: { model.formValue(input, in: form)?.stringValue ?? "" },
            set: { model.setFormValue(.string($0), for: input, in: form) })
    }
}

/// A field with an error: a border in the error colour.
private struct PanelFieldErrorBorder: ViewModifier {
    let error: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if error {
                RoundedRectangle(cornerRadius: radius).strokeBorder(.statusError)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// The sheet a button's form opens: the form, Cancel closes it (so does Esc); a clean answer to its submit closes it.
struct PanelFormSheet: ViewModifier {
    let runner: PanelActionRunner
    let live: Bool

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { live && runner.model.sheet != nil },
            set: { if !$0, let sheet = runner.model.sheet { runner.model.cancel(sheet) } }
        )) {
            if let form = runner.model.sheet {
                PanelFormView(form: form, runner: runner, inSheet: true)
                    .frame(minWidth: ContentWidth.statePanel)
                    // A dismissal mid-submit can't close it (Cancel waits too): the model would keep the sheet.
                    .interactiveDismissDisabled(runner.model.isSubmitting(form))
            }
        }
    }
}
