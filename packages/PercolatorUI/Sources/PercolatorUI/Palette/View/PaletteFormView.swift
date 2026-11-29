import SwiftUI

/// A pushed form: its fields, the error the last submit returned, and the submit button (↵ submits too). The model owns
/// which field is focused (the Mac panel's ⇥ / ⇧⇥); the view mirrors it.
public struct PaletteFormView: View {
    @Bindable var model: PaletteModel
    let form: PaletteForm
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paletteGeometry) private var geometry

    public init(model: PaletteModel, form: PaletteForm) {
        self.model = model
        self.form = form
    }

    public var body: some View {
        let validation = model.formValidation
        VStack(alignment: .leading, spacing: Spacing.l) {
            ForEach(model.visibleFormFields) { field in
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(field.label).font(.callout).foregroundStyle(.secondary)
                    switch field.kind {
                    case .text:
                        // The prompt: what the form suggested for this value (a new worktree's branch), else its own.
                        TextField(field.placeholder, text: binding(field.id), prompt: Text(model.formPlaceholders[field.id] ?? field.placeholder))
                            .textFieldStyle(.roundedBorder)
                            .focused($focused, equals: field.id)
                            .accessibilityIdentifier("palette-form-field-\(field.id)")
                    case .choice(let options):
                        choice(field.id, options: options)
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
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: validation.problems)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.visibleFormFields.map(\.id))
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.formError)
        .padding(geometry.formPadding)
        .onAppear { Task { @MainActor in focused = model.formFocus } }
        .onChange(of: model.formFocus) { _, id in focused = id }
        .onChange(of: focused) { _, id in if let id { model.formFocus = id } }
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
