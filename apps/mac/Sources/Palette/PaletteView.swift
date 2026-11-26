import PercolatorClient
import PercolatorUI
import SwiftUI

/// The Mac renderer of a `PaletteModel` (#863): field with breadcrumb and host chips, the sections or a pushed page or
/// the ⌘K action list, and the footer. Keys are the panel's (`PalettePanel`); clicks select and run rows.
struct PaletteView: View {
    @Bindable var model: PaletteModel
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            Divider()
            footer
        }
        // The panel's `NSGlassEffectView` is the background (Liquid Glass over whatever is behind the window).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette")
        // The ⌘K action list floats over the content (#904); its own field takes the typing, back to this one on close.
        .overlay(alignment: .bottomTrailing) {
            if let list = model.actionList {
                PaletteActionMenu(model: model, list: list)
                    .transition(.identity)
            }
        }
        .onAppear { Task { @MainActor in fieldFocused = true } }
        .onChange(of: model.actionList != nil) { _, shown in
            if !shown { Task { @MainActor in fieldFocused = true } }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Spacing.m) {
            ForEach(Array(model.breadcrumb.enumerated()), id: \.offset) { _, title in
                Text(title)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, Spacing.xxs)
                    .background(.quaternary, in: Capsule())
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("palette-breadcrumb")
            // New Session's composer is its field; Add Project's browser has none.
            if model.form == nil, model.newSession == nil, model.addProject == nil {
                TextField(placeholder, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("palette-field")
            } else {
                Spacer()
            }
            if model.isSearching {
                ProgressView().controlSize(.small)
            }
            if model.context.hosts.count > 1, model.page == nil {
                Text(model.hostScopeTitle ?? String(localized: "All hosts"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("⌥⇥ switches the host")
                    .accessibilityIdentifier("palette-host-scope")
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
    }

    /// The privacy pane can only be opened on the Mac showing the palette.
    @MainActor private static let openPrivacySettings: @MainActor @Sendable () -> Void = {
        NSWorkspace.shared.open(FullDiskAccessNotice.settingsURL)
    }

    private var placeholder: String {
        if let scope = model.scope, model.page == nil { return String(localized: "Search \(scope.title)") }
        return String(localized: "Search for anything")
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let form = model.form {
            PaletteFormView(model: model, form: form)
        } else if let draft = model.newSession {
            NewSessionView(model: model, draft: draft)
        } else if let draft = model.addProject {
            AddProjectView(draft: draft, openPrivacySettings: draft.isLocal ? Self.openPrivacySettings : nil)
        } else if model.rows.isEmpty {
            Text(model.query.isEmpty ? String(localized: "Type to search") : String(localized: "No results"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("palette-empty")
        } else {
            rowList
        }
    }

    private var rowList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { section in
                        if !section.section.title.isEmpty {
                            Text(section.section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, Spacing.l)
                                .padding(.top, Spacing.m)
                                .padding(.bottom, Spacing.xs)
                                .accessibilityIdentifier("palette-section-\(section.id)")
                        }
                        ForEach(section.rows) { row in
                            PaletteRowView(row: row, selected: row.id == model.selectedID, showsHost: model.hostScope == .all,
                                           hostName: hostName(row.item.host))
                                .id(row.id)
                                .onTapGesture {
                                    model.selectedID = row.id
                                    model.handle(.enter)
                                }
                        }
                    }
                }
                .padding(Spacing.xs)
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    private func hostName(_ ref: HostRef?) -> String? {
        ref.flatMap { ref in model.context.hosts.first { $0.ref == ref }?.name }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Spacing.l) {
            Spacer()
            if let draft = model.newSession {
                hint(String(localized: "Create"), "↵").accessibilityIdentifier("palette-footer-primary").opacity(draft.isCreating ? 0.5 : 1)
                hint(String(localized: "New line"), "⇧↵")
                hint(String(localized: "Options"), "⌘K").accessibilityIdentifier("palette-footer-actions")
            } else if model.addProject != nil {
                hint(String(localized: "Add"), "↵").accessibilityIdentifier("palette-footer-primary")
                hint(String(localized: "Open folder"), "⌘↓")
                hint(String(localized: "Enclosing folder"), "⌘↑")
            } else if model.form == nil {
                if let primary = model.footer.primary {
                    hint(primary.title, "↵").accessibilityIdentifier("palette-footer-primary")
                }
                if let secondary = model.footer.secondary {
                    hint(secondary.title, "⌘↵").accessibilityIdentifier("palette-footer-secondary")
                }
                if model.footer.primary != nil {
                    hint(String(localized: "Actions"), "⌘K").accessibilityIdentifier("palette-footer-actions")
                }
            }
        }
        // Hidden, not removed, while the ⌘K list is open: dropping the keycaps shrinks the bar and moves the divider.
        .opacity(model.actionList == nil ? 1 : 0)
        .accessibilityHidden(model.actionList != nil)
        .font(.caption)
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m)
        .frame(minHeight: 32)
    }

    private func hint(_ title: String, _ keys: String) -> some View {
        HStack(spacing: Spacing.xs) {
            Text(title)
            PaletteKeycaps(keys: keys)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One row: symbol, title with the matched characters emphasised, subtitle, its host when the palette spans hosts, and
/// its command's shortcut.
private struct PaletteRowView: View {
    let row: PaletteRow
    let selected: Bool
    let showsHost: Bool
    let hostName: String?

    var body: some View {
        HStack(spacing: Spacing.m) {
            if let symbol = row.item.symbol {
                Image(systemName: symbol).frame(width: 18)
            }
            if let snippet = row.item.snippet {
                // A transcript hit: its matched line over who said it and where.
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(Self.emphasised(snippet)).lineLimit(1)
                    if let subtitle = row.item.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else {
                Text(Self.emphasised(row.item.title, offsets: row.match.offsets))
                    .lineLimit(1)
                if let subtitle = row.item.subtitle {
                    Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if showsHost, let hostName {
                Text(hostName).font(.caption).foregroundStyle(.secondary)
            }
            if let shortcut = row.item.shortcut {
                PaletteKeycaps(keys: shortcut).accessibilityHidden(true)  // the row's value carries it
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([row.item.title, row.item.subtitle, showsHost ? hostName : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(row.item.shortcut ?? "")
        .accessibilityIdentifier("palette-row-\(row.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func emphasised(_ snippet: PaletteSnippet) -> AttributedString {
        snippet.runs.reduce(into: AttributedString()) { result, run in
            var piece = AttributedString(run.text)
            if run.isMatch {
                piece.font = .body.bold()
                piece.backgroundColor = Color.accentColor.opacity(0.25)
            }
            result += piece
        }
    }

    static func emphasised(_ title: String, offsets: [Int]) -> AttributedString {
        let marked = Set(offsets)
        var result = AttributedString()
        for (offset, character) in title.enumerated() {
            var piece = AttributedString(String(character))
            if marked.contains(offset) { piece.font = .body.bold() }
            result += piece
        }
        return result
    }
}

/// A pushed form: its fields, the error the last submit returned, and the submit button (↵ submits too).
private struct PaletteFormView: View {
    @Bindable var model: PaletteModel
    let form: PaletteForm
    @FocusState private var focused: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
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
                        // A button per option (each keeps its own id, which a segmented `Picker` doesn't).
                        ControlGroup {
                            ForEach(options) { option in
                                let selected = model.formValues[field.id] == option.id
                                Button { model.formValues[field.id] = option.id } label: { Text(option.title) }
                                    .tint(selected ? .accentColor : nil)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                                    .accessibilityIdentifier("palette-form-choice-\(field.id)-\(option.id)")
                            }
                        }
                        .fixedSize()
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
        .padding(Spacing.xl)
        // The model owns which field is focused (⇥ / ⇧⇥ come through the panel's keys); the view mirrors it.
        .onAppear { Task { @MainActor in focused = model.formFocus } }
        .onChange(of: model.formFocus) { _, id in focused = id }
        .onChange(of: focused) { _, id in if let id { model.formFocus = id } }
    }

    private func binding(_ id: String) -> Binding<String> {
        Binding(get: { model.formValues[id] ?? "" }, set: { model.formValues[id] = $0 })
    }
}
