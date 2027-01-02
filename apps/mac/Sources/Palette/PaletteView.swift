import AppKit
import PercolatorUI
import SwiftUI

/// The Mac renderer of a `PaletteModel` (#863): field with breadcrumb and host chips, the shared result list
/// (`PaletteResultsView`, #1081) or a pushed page or the ⌘K action list, and the footer. Keys are the panel's
/// (`PalettePanel`); clicks select and run rows.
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
        .environment(\.paletteProjectIcons, model.projectIcons)
        .onAppear {
            Task { @MainActor in
                fieldFocused = true
                // An opening query (⌘L's `:`, #1171) gets the caret after it, never selected (typing would replace it).
                guard !model.query.isEmpty else { return }
                await Task.yield()
                NSApp.sendAction(#selector(NSResponder.moveToEndOfDocument(_:)), to: nil, from: nil)
            }
        }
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
            // New Session's composer is its field; the folder browsers have none.
            if !model.hidesField {
                TextField(placeholder, text: $model.query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .accessibilityIdentifier("palette-field")
            } else {
                Spacer()
                if let draft = model.addProject { AddProjectTabs(draft: draft) }
            }
            if model.isSearching {
                ProgressView().controlSize(.small)
            }
            if let destination = model.destinationTitle, let symbol = model.destinationSymbol {
                Button {
                    model.cycleDestination()
                } label: {
                    HStack(spacing: Spacing.s) {
                        Label(destination, systemImage: symbol)
                            .font(.callout)
                        // Hidden, not removed, under the ⌘K list, as the footer's keycaps are.
                        PaletteKeycaps(keys: "⇥")
                            .opacity(model.actionList == nil ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Where it opens: ⇥ switches Main, Side and Bottom")
                .accessibilityLabel("Opens in \(destination)")
                .accessibilityIdentifier("palette-destination")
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
            AddProjectView(draft: draft, openPrivacySettings: draft.isLocal ? Self.openPrivacySettings : nil) { model.pushPage($0) }
        } else if let picker = model.location {
            LocationPickerView(model: picker, openPrivacySettings: Self.openPrivacySettings) { model.chooseLocation() }
        } else {
            PaletteResultsView(model: model)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Spacing.l) {
            Spacer()
            if let draft = model.newSession {
                hint(String(localized: "Create"), "↵").accessibilityIdentifier("palette-footer-primary").opacity(draft.isCreating ? 0.5 : 1)
                hint(String(localized: "New line"), "⇧↵")
                hint(String(localized: "Options"), "⌘K").accessibilityIdentifier("palette-footer-actions")
            } else if model.addProject != nil || model.location != nil {
                if let title = model.addProject.map(\.primaryTitle) ?? String(localized: "Choose") {
                    hint(title, "↵").accessibilityIdentifier("palette-footer-primary")
                }
                if model.addProject?.browsesFolders != false {
                    hint(String(localized: "Open folder"), "⌘↓")
                    hint(String(localized: "Enclosing folder"), "⌘↑")
                }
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
