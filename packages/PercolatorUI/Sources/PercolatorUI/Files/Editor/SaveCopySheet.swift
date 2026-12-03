import SwiftUI

/// "Save a Copy…" (#1175): pick a workspace folder, name the copy, confirm replacing a taken name. What it does is
/// `SaveCopyModel`; `saved` gets the copy's workspace-relative path (the host opens it), `cancel` dismisses.
public struct SaveCopySheet: View {
    let model: SaveCopyModel
    let saved: (String) -> Void
    let cancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: SaveCopyModel, saved: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        self.model = model
        self.saved = saved
        self.cancel = cancel
    }

    public var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Save a Copy", bundle: .module).font(.headline)
            Text("The file can't be saved here. Save its text as a new file in this session's workspace.", bundle: .module)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            breadcrumbs
            folderList
            TextField(String(localized: "Name", bundle: #bundle), text: $model.name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("save-copy-name")
                .onSubmit { submit() }
            if let message {
                Text(verbatim: message)
                    .font(.callout)
                    .foregroundStyle(Color.statusWaiting)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("save-copy-error")
                    .transition(.opacity)
            }
            HStack {
                Spacer()
                Button(String(localized: "Cancel", bundle: #bundle), role: .cancel, action: cancel)
                    .keyboardShortcut(.cancelAction)
                    .disabled(!model.canCancel)
                    .accessibilityIdentifier("save-copy-cancel")
                Button(String(localized: "Save", bundle: #bundle), action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSave)
                    .accessibilityIdentifier("save-copy-save")
            }
        }
        .padding(Spacing.l)
        .frame(width: ContentWidth.saveCopySheet)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: message)
        .task { await model.load() }
        .alert(
            String(localized: "“\(model.name.trimmingCharacters(in: .whitespacesAndNewlines))” already exists. Replace it?", bundle: #bundle),
            // The buttons decide: the alert writes `false` before its button's action runs, which must still find
            // `confirmReplace`.
            isPresented: Binding(get: { model.phase == .confirmReplace }, set: { _ in })
        ) {
            Button(String(localized: "Replace", bundle: #bundle), role: .destructive) {
                Task { if let path = await model.confirmReplace() { saved(path) } }
            }
            .accessibilityIdentifier("save-copy-replace")
            Button(String(localized: "Cancel", bundle: #bundle), role: .cancel) { model.cancelReplace() }
        }
        // A container: its id must not replace the field's, the crumbs' and the buttons' own.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("save-copy-sheet")
    }

    private var message: String? {
        if case .failed(let text) = model.phase { return text }
        return model.nameProblem
    }

    private func submit() {
        guard model.canSave else { return }
        Task { if let path = await model.submit() { saved(path) } }
    }

    private var breadcrumbs: some View {
        HStack(spacing: Spacing.xs) {
            Button { Task { await model.up() } } label: {
                Label { Text("Enclosing Folder", bundle: .module) } icon: { Image(systemName: "chevron.up") }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .disabled(model.folder.isEmpty)
            .help(Text("Enclosing Folder", bundle: .module))
            .accessibilityLabel(Text("Enclosing Folder", bundle: .module))
            .accessibilityIdentifier("save-copy-up")
            ForEach(model.breadcrumbs) { crumb in
                if crumb.path != "" { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                Button(crumb.name) { Task { await model.go(to: crumb.path) } }
                    .buttonStyle(.borderless)
                    .lineLimit(1)
                    .accessibilityIdentifier("save-copy-crumb-\(crumb.path)")
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }

    private var folderList: some View {
        // A plain scroll view, not a `List`: a list row takes the click as a selection before the row's button sees it.
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let error = model.listingError {
                    Text(verbatim: error).foregroundStyle(.secondary).accessibilityIdentifier("save-copy-listing-error")
                } else if model.isLoading {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                } else if model.folders.isEmpty {
                    Text("No folders", bundle: .module).foregroundStyle(.secondary)
                }
                ForEach(model.folders, id: \.self) { name in
                    Button { Task { await model.open(name) } } label: {
                        Label { Text(verbatim: name) } icon: { Image(systemName: "folder") }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("save-copy-folder-\(name)")
                }
            }
            .padding(Spacing.s)
        }
        .frame(height: 220)
        .background(Color.platformTextBackground, in: RoundedRectangle(cornerRadius: 6))
    }
}
