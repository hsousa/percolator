import SwiftUI

/// A pushed form: its fields, the error the last submit returned, and the submit button (↵ submits too). The model owns
/// which field is focused (the Mac panel's ⇥ / ⇧⇥); the view mirrors it.
public struct PaletteFormView: View {
    @Bindable var model: PaletteModel
    let form: PaletteForm
    @FocusState private var focused: String?
    @State private var fieldsHeight: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paletteGeometry) private var geometry

    public init(model: PaletteModel, form: PaletteForm) {
        self.model = model
        self.form = form
    }

    public var body: some View {
        let validation = model.formValidation
        VStack(alignment: .leading, spacing: 0) {
            // As tall as its fields while they fit; the submit button below never scrolls away.
            ScrollView {
                fields(validation)
                    .padding(geometry.formPadding)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fieldsHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: fieldsHeight)
            footer(validation).padding([.horizontal, .bottom], geometry.formPadding)
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: validation.problems)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.visibleFormFields.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.formError)
        .onAppear { Task { @MainActor in focused = model.formFocus } }
        .onChange(of: model.formFocus) { _, id in focused = id }
        .onChange(of: focused) { _, id in if let id { model.formFocus = id } }
    }

    private func fields(_ validation: PaletteFormValidation) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            ForEach(model.visibleFormFields) { field in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    if field.kind != .toggle { Text(field.label).font(.callout).foregroundStyle(.secondary) }
                    switch field.kind {
                    case .text:
                        // The prompt: what the form suggested for this value (a new worktree's branch), else its own.
                        TextField(field.placeholder, text: binding(field.id), prompt: Text(model.formPlaceholders[field.id] ?? field.placeholder))
                            .modifier(ExactText(isExact: field.isExact))
                            .textFieldStyle(.roundedBorder)
                            .focused($focused, equals: field.id)
                            .accessibilityIdentifier("palette-form-field-\(field.id)")
                    case .choice(let options):
                        choice(field.id, options: options)
                    case .textarea:
                        TextField(field.placeholder, text: binding(field.id), axis: .vertical)
                            .lineLimit(3...8)
                            .modifier(ExactText(isExact: field.isExact))
                            .textFieldStyle(.roundedBorder)
                            .focused($focused, equals: field.id)
                            .accessibilityIdentifier("palette-form-field-\(field.id)")
                    case .menu(let options):
                        Picker(field.label, selection: binding(field.id)) {
                            ForEach(options) { Text($0.title).tag($0.id) }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .accessibilityIdentifier("palette-form-field-\(field.id)")
                    case .toggle:
                        Toggle(field.label, isOn: Binding(
                            get: { model.formValues[field.id] == "true" }, set: { model.formValues[field.id] = $0 ? "true" : "false" }))
                            .accessibilityIdentifier("palette-form-field-\(field.id)")
                    }
                    if let help = field.help {
                        Text(verbatim: help).font(.caption).foregroundStyle(.secondary)
                    }
                    if let problem = validation.problems[field.id] {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.statusError)
                            .transition(.opacity)
                            .accessibilityIdentifier("palette-form-problem-\(field.id)")
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footer(_ validation: PaletteFormValidation) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            if let error = model.formError {
                Text(error).foregroundStyle(.statusError).transition(.opacity).accessibilityIdentifier("palette-form-error")
            }
            HStack {
                Spacer()
                Button(form.submitTitle) { model.handle(.enter) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isSubmitting || !validation.canSubmit)
                    .accessibilityIdentifier("palette-form-submit")
            }
        }
    }

    @ViewBuilder
    private func choice(_ fieldID: String, options: [PaletteFormField.Option]) -> some View {
        switch geometry.choiceStyle {
        case .buttons:
            // A button per option (each keeps its own id, which a segmented `Picker` doesn't on the Mac).
            ControlGroup {
                ForEach(options) { option in
                    let selected = model.formValues[fieldID] == option.id
                    Button { model.formValues[fieldID] = option.id } label: { Text(option.title) }
                        .tint(selected ? .accentColor : nil)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("palette-form-choice-\(fieldID)-\(option.id)")
                }
            }
            .fixedSize()
        case .segmented:
            Picker(selection: binding(fieldID)) {
                ForEach(options) { option in
                    Text(option.title).tag(option.id)
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("palette-form-choice-\(fieldID)")
        }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { model.formValues[id] ?? "" }, set: { model.formValues[id] = $0 })
    }
}
