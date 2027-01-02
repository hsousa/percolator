import PercolatorClient
import PercolatorUI
import SwiftUI

/// One open palette (#1082): the sheet's / panel's identity, so a new palette starts fresh.
@MainActor final class PalettePresentation: Identifiable {
    let id = UUID()
    let model: PaletteModel

    init(model: PaletteModel) {
        self.model = model
    }
}

/// Compact width: a `.large` sheet, field pinned at the top with the keyboard up; pages push in the sheet's own
/// `NavigationStack` (its back button pops them); swipe down closes.
struct PaletteSheet: View {
    @Bindable var model: PaletteModel

    /// The stack's root level: 0 = the list, 1 = the page the palette opened on (New Session, #1083: backing out of
    /// it closes the palette, so it is the root, never a level over an empty list).
    private var base: Int { model.opensOnPage ? 1 : 0 }

    /// One level per pushed page; the stack's back button (or swipe) pops through the model.
    private var path: Binding<[Int]> {
        Binding(get: { model.pages.count > base ? Array((base + 1)...model.pages.count) : [] }, set: { path in
            // Back one level at a time (an open ⌘K list closes first); bounded, never a loop on a page that stays.
            var tries = 0
            while model.pages.count - base > path.count, tries < 8 {
                model.handle(.escape)
                tries += 1
            }
        })
    }

    var body: some View {
        NavigationStack(path: path) {
            PaletteScreen(model: model, level: base)
                .navigationDestination(for: Int.self) { level in
                    PaletteScreen(model: model, level: level)
                }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .environment(\.paletteGeometry, .touch)
        .environment(\.paletteProjectIcons, model.projectIcons)
    }
}

/// Regular width: a floating glass panel centred over the lightly dimmed app (Mac-like); pages replace the list in it.
struct PaletteFloatingPanel: View {
    @Bindable var model: PaletteModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let maxHeight: CGFloat = 560

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.close() }
                .accessibilityElement()
                .accessibilityLabel("Close")
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("palette-dim")
            VStack(spacing: 0) {
                if model.page != nil {
                    HStack {
                        // The page it opened on (New Session, #1083) is the root: backing out of it closes.
                        if model.opensOnPage, model.pages.count == 1 {
                            Button("Close", systemImage: "xmark") { model.close() }
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("palette-close")
                        } else {
                            Button("Back", systemImage: "chevron.backward") { model.handle(.escape) }
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("palette-back")
                        }
                        Text(model.page?.title ?? "").font(.headline).lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, Spacing.s)
                    Divider()
                }
                PaletteBody(model: model)
            }
            .frame(maxHeight: Self.maxHeight)
            .contentColumn(ContentWidth.palette)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 24))
            .padding(.horizontal, Spacing.l)
            .padding(.top, 80)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.96).combined(with: .opacity))
        }
        .environment(\.paletteGeometry, .touch)
        .environment(\.paletteProjectIcons, model.projectIcons)
    }
}

/// A sheet level: the field and content while it is the top level, the stack title otherwise.
private struct PaletteScreen: View {
    @Bindable var model: PaletteModel
    let level: Int

    /// The stack's root (the list, or the page the palette opened on): it carries Close.
    private var isRoot: Bool { level == (model.opensOnPage ? 1 : 0) }

    var body: some View {
        // Only the top level draws (a level under it would hold a second field with the same id).
        Group {
            if level == model.pages.count { PaletteBody(model: model) } else { Color.clear }
        }
            .navigationTitle(level == 0 ? String(localized: "Search") : (model.pages.indices.contains(level - 1) ? model.pages[level - 1].title : ""))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isRoot {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { model.close() }
                            .accessibilityIdentifier("palette-close")
                    }
                }
            }
    }
}

/// Field (with the scope and host chips) over the shown content; hardware keys as on the Mac.
struct PaletteBody: View {
    @Bindable var model: PaletteModel
    @FocusState private var fieldFocused: Bool
    @Environment(\.paletteGeometry) private var geometry

    var body: some View {
        VStack(spacing: 0) {
            if showsField {
                field
                if !model.chipScopes.isEmpty || !model.hostScopes.isEmpty || model.destinationTitle != nil, model.actionList == nil {
                    chips
                }
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette")
        .task { fieldFocused = true }
    }

    /// New Session's composer is its own field; Add Project's browser and forms have none.
    private var showsField: Bool { !model.hidesField }

    private var field: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: model.actionList == nil ? "magnifyingglass" : "list.bullet").foregroundStyle(.secondary)
            TextField(placeholder, text: $model.fieldText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($fieldFocused)
                .onSubmit {
                    model.handle(.enter)
                    fieldFocused = true
                }
                .onKeyPress(phases: .down) { press in key(press) }
                .accessibilityIdentifier("palette-field")
            if model.isSearching { ProgressView() }
        }
        .padding(.horizontal, Spacing.l)
        .frame(minHeight: 52)
    }

    private var placeholder: String {
        if let list = model.actionList { return String(localized: "Actions for \(list.title)") }
        if let scope = model.scope, model.page == nil { return String(localized: "Search \(scope.title)") }
        return String(localized: "Search for anything")
    }

    /// ↑↓ ⇥ ⇧⇥ Esc ⌘↵ (↵ is `onSubmit`); a key the model doesn't take stays the field's.
    private func key(_ press: KeyPress) -> KeyPress.Result {
        let handled: Bool = switch press.key {
        case .upArrow: model.handle(.up)
        case .downArrow: model.handle(.down)
        case .tab: model.handle(press.modifiers.contains(.shift) ? .shiftTab : press.modifiers.contains(.option) ? .optionTab : .tab)
        case .escape: model.handle(.escape)
        case .return where press.modifiers.contains(.command): model.handle(.commandEnter)
        case .delete where model.fieldText.isEmpty: model.handle(.backspaceOnEmpty)
        default: false
        }
        return handled ? .handled : .ignored
    }

    // MARK: Chips

    private var chips: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Spacing.s) {
                // Open…'s destination (#1428): a tap moves it on, as ⇥ does.
                if let destination = model.destinationTitle, let symbol = model.destinationSymbol {
                    Button { model.cycleDestination() } label: {
                        chipLabel(Text("\(Image(systemName: symbol)) \(destination)"), selected: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Opens in \(destination)")
                    .accessibilityIdentifier("palette-destination")
                }
                ForEach(model.chipScopes, id: \.id) { scope in
                    let selected = model.scope?.id == scope.id
                    Button { model.toggleScope(scope.id) } label: {
                        chipLabel(Text(scope.title), selected: selected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("palette-scope-\(scope.id)")
                    .accessibilityValue(selected ? "selected" : "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if !model.hostScopes.isEmpty {
                    Menu {
                        ForEach(model.hostScopes, id: \.self) { target in
                            Button(title(of: target)) { model.setHostScope(target) }
                        }
                    } label: {
                        chipLabel(Text("\(model.hostScopeTitle ?? String(localized: "All hosts")) \(Image(systemName: "chevron.down"))"), selected: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("palette-host-scope")
                }
            }
            .padding(.horizontal, Spacing.l)
        }
        .scrollIndicators(.hidden)
    }

    /// Compact capsule, hit area at least `chipMinSize` both ways (the visual row stays short).
    private func chipLabel(_ text: Text, selected: Bool) -> some View {
        text
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.fill.tertiary), in: Capsule())
            .frame(minWidth: geometry.chipMinSize, minHeight: geometry.chipMinSize)
            .contentShape(Rectangle())
    }

    private func title(of target: PaletteHostScope) -> String {
        switch target {
        case .all: String(localized: "All Hosts")
        case .host(let ref): model.context.hosts.first { $0.ref == ref }?.name ?? ref.rawValue
        }
    }

    // MARK: Content

    @ViewBuilder private var content: some View {
        if let list = model.actionList {
            // ⌘K on a hardware keyboard: the selected row's actions (touch long-presses the row instead).
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(list.actions.enumerated()), id: \.element.id) { index, action in
                        Button { model.performAction(at: index) } label: {
                            PaletteActionLabel(action: action)
                                .frame(maxWidth: .infinity, minHeight: geometry.rowMinHeight, alignment: .leading)
                                .padding(.horizontal, geometry.rowHorizontalPadding)
                                .background(index == list.selected ? Color.accentColor.opacity(0.2) : .clear,
                                            in: RoundedRectangle(cornerRadius: geometry.selectionCornerRadius))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("palette-action-\(action.id)")
                        .accessibilityAddTraits(action.isChecked ? .isSelected : [])
                    }
                }
                .padding(geometry.sectionHorizontalInset)
            }
        } else if let form = model.form {
            PaletteFormView(model: model, form: form)
        } else if let draft = model.newSession {
            NewSessionView(model: model, draft: draft)
        } else if let draft = model.addProject {
            AddProjectView(draft: draft) { model.pushPage($0) }
        } else if let picker = model.location {
            LocationPickerView(model: picker) { model.chooseLocation() }
        } else {
            PaletteResultsView(model: model)
        }
    }
}
