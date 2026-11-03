import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import UniformTypeIdentifiers

/// The Settings Icon row's tile: the project's effective icon; click opens the picker (`settings-icon`).
struct IconTileButton: View {
    let project: Project
    let host: HostScope
    let scope: SettingScope
    let onReset: @MainActor () async throws -> Void
    /// Outlives the popover: the system closes it while the file panel is key, and this state survives that.
    @State private var flow = IconPickerFlow()

    var body: some View {
        let icon = ProjectIcon(resolved: project.settings?.effectiveIcon)
        let data: Data? = if case .image(let token) = icon { host.projectIcons.image(for: project.id, token: token) } else { nil }
        let value = Self.valueText(SettingsModel.iconDisplay(project.settings))
        Button { flow.isPresented.toggle() } label: {
            // Keyed on the value (a grouped-Form duplicate keeps its first value otherwise); the popover's owner
            // (this button) is never recreated, so an external change doesn't close the popover.
            ProjectTile(
                icon: icon, tint: ProjectTint.shown(project.settings), selected: false,
                image: data.map { ProjectTileImage(project: project.id, data: $0) })
                .id(value)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Project icon"))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier("settings-icon")
        .popover(isPresented: $flow.isPresented, arrowEdge: .bottom) {
            IconPickerPopover(project: project, host: host, scope: scope, flow: flow, onReset: onReset)
        }
    }

    /// The current value in words (the button's accessibility value: the symbol name, image file name, or Default).
    static func valueText(_ display: SettingsModel.IconDisplay) -> String {
        switch display {
        case .symbol(let name), .image(let name): name
        case .none: String(localized: "Default")
        }
    }
}

/// The icon picker (300 pt): Symbol | Image | Search, and Reset to default. Every choice is written in the scope the
/// row's scope button currently shows (`IconPickerModel.scopeAction`); a failure shows inline and the popover stays open.
struct IconPickerPopover: View {
    let project: Project
    let host: HostScope
    let scope: SettingScope
    let flow: IconPickerFlow
    let onReset: @MainActor () async throws -> Void
    @State private var isDropTargeted = false

    private var display: SettingsModel.IconDisplay { SettingsModel.iconDisplay(project.settings) }
    private var tab: IconPickerModel.Tab { flow.chosenTab ?? IconPickerModel(display: display).tab }
    private var action: SettingScopeAction { IconPickerModel.scopeAction(for: scope) }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            // Segment ids are not reliably exposed by the macOS segmented control: the id is on the control and its
            // segments are found by title (Symbol, Image, Search).
            Picker("Icon source", selection: Binding(get: { tab }, set: { flow.chosenTab = $0; flow.clearError() })) {
                Text("Symbol").tag(IconPickerModel.Tab.symbol)
                Text("Image").tag(IconPickerModel.Tab.image)
                Text("Search").tag(IconPickerModel.Tab.search)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("icon-picker-tabs")
            content
            if let errorText = flow.errorText ?? searchFailure {
                Text(verbatim: errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("icon-picker-error")
            }
            Divider()
            Button("Reset to default") { apply(onReset) }
                .buttonStyle(.link)
                .disabled(flow.isWorking || !scope.menuActions.contains(.resetToDefault))
            .accessibilityIdentifier("icon-picker-reset")
        }
        .padding(Spacing.l)
        .frame(width: 300)
    }

    /// A failed search's message, shown in the error slot while the Search tab is up.
    private var searchFailure: String? {
        guard tab == .search, case .failed(let message) = flow.searchState else { return nil }
        return message
    }

    @ViewBuilder private var content: some View {
        switch tab {
        case .symbol:
            let current: String? = if case .symbol(let name) = display { name } else { nil }
            SymbolGrid(current: current) { name in apply { try await host.store.setIcon(.symbol(name), project: project.id, scope: action) } }
        case .image: imageTab
        case .search:
            IconSearchTab(project: project, icons: host.projectIcons, flow: flow) { candidate in
                let flow = flow
                let store = host.store
                let id = project.id
                let action = action
                Task { _ = await flow.pick(candidate, project: id, scope: action, store: store) }
            } onSearch: {
                let flow = flow
                let store = host.store
                let id = project.id
                Task { _ = await flow.search(id, store: store) }
            }
        }
    }

    private var imageTab: some View {
        VStack(spacing: Spacing.m) {
            Button("Choose…") { chooseFile() }
                .disabled(flow.isWorking)
                .accessibilityIdentifier("icon-picker-choose-image")
            Text("or drop an image here")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isDropTargeted ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), style: StrokeStyle(lineWidth: 1, dash: [4]))
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first, !flow.isWorking else { return false }
            importImage(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = SettingsModel.iconImageExtensions.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // The panel may close the popover (it is transient); `flow` outlives it, so a failure re-presents it with the
        // error, and Cancel re-presents it as it was.
        guard panel.runModal() == .OK, let url = panel.url else {
            flow.isPresented = true
            return
        }
        importImage(url)
    }

    private func importImage(_ url: URL) {
        apply { try await host.store.importIconImage(fileURL: url, project: project.id, scope: action) }
    }

    /// Runs a choice; success closes the popover, a failure shows inline (`IconPickerFlow.run`).
    private func apply(_ work: @escaping @MainActor () async throws -> Void) {
        let flow = flow
        Task { _ = await flow.run(work) }
    }
}

/// The picker's Search tab: "Search project", then the daemon's ranked candidates as a 3-column preview grid (current
/// image highlighted), "Nothing found", or nothing (a failure shows in the popover's error slot).
private struct IconSearchTab: View {
    let project: Project
    let icons: ProjectIconCache
    let flow: IconPickerFlow
    let onPick: @MainActor (IconCandidate) -> Void
    let onSearch: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let columnCount = 3

    var body: some View {
        VStack(spacing: Spacing.m) {
            Button("Search project", action: onSearch)
                .disabled(flow.searchState == .searching || flow.isWorking)
                .accessibilityIdentifier("icon-picker-search-project")
            switch flow.searchState {
            case .idle, .failed:
                EmptyView()
            case .searching:
                ProgressView().controlSize(.small)
                    .transition(.opacity)
            case .empty:
                Text("Nothing found")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("icon-picker-nothing-found")
                    .transition(.opacity)
            case .results(let candidates):
                ScrollView {
                    // Not lazy: a lazy grid in this popover's ScrollView measured 0 high (no tiles, found in the UI test).
                    Grid(horizontalSpacing: Spacing.s, verticalSpacing: Spacing.s) {
                        ForEach(Array(stride(from: 0, to: candidates.count, by: Self.columnCount)), id: \.self) { start in
                            GridRow {
                                ForEach(start ..< min(start + Self.columnCount, candidates.count), id: \.self) { index in
                                    IconCandidateTile(
                                        project: project.id, candidate: candidates[index], index: index,
                                        state: icons.previewState(for: project.id, path: candidates[index].path, token: candidates[index].token),
                                        isCurrent: IconPickerModel.isCurrent(candidates[index], settings: project.settings),
                                        isDisabled: flow.isWorking
                                    ) { onPick(candidates[index]) }
                                }
                            }
                        }
                    }
                }
                // Fixed, not `maxHeight`: a ScrollView's ideal height is tiny, so the popover sized itself to a sliver.
                .frame(height: 240)
                .transition(.opacity)
            }
        }
        // As tall as the Symbol tab (filter field + 170 pt grid) before there are results.
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .top)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: flow.searchState)
    }
}

/// One candidate: preview, file name, where it was found; the current image is outlined in the accent colour.
private struct IconCandidateTile: View {
    let project: ProjectID
    let candidate: IconCandidate
    let index: Int
    let state: ProjectIconCache.PreviewState
    let isCurrent: Bool
    let isDisabled: Bool
    let onPick: () -> Void

    var body: some View {
        let name = IconPickerModel.fileName(of: candidate)
        let kind = IconPickerModel.kindText(candidate.kind)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        Button(action: onPick) {
            VStack(spacing: Spacing.xs) {
                ProjectIconPreview(project: project, path: candidate.path, token: candidate.token, state: state)
                Text(verbatim: name)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(verbatim: kind)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(Spacing.xs)
            .frame(maxWidth: .infinity)
            .background(isCurrent ? AnyShapeStyle(Color.accentColor.opacity(0.15)) : AnyShapeStyle(.clear), in: shape)
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2).opacity(isCurrent ? 1 : 0) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(candidate.path)
        .accessibilityLabel(Text(verbatim: "\(name), \(kind)"))
        .accessibilityValue(isCurrent ? Text("Current") : Text(verbatim: ""))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("icon-picker-candidate-\(index)")
    }
}
