import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What Percolator may prune in the project's checkouts (#1730, ADR 0017), git projects only: how many rules `disk.disposable`
/// has, with its scope, and Edit… (the sheet: `SceneModel.cleanupRules`). Rules: Client `CleanupRulesSettings`.
struct CleanupRulesSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let cleanup = CleanupRulesSettings(project: project)
        Section {
            ScopedSettingRow(title: "Cleanup Rules", key: .disposable, project: project, scene: scene, host: host) {
                HStack(spacing: Spacing.m) {
                    Text(verbatim: cleanup.countText)
                        .id(cleanup.countText)
                        .accessibilityIdentifier("settings-cleanup-count")
                    Button("Edit…") { scene.cleanupRules = CleanupRulesModel(project: project, store: host.store) }
                        .accessibilityIdentifier("settings-cleanup-edit")
                }
            }
        } footer: {
            Text("Build output Percolator may delete in this project’s folder and worktrees, after a session is archived, once a day, and when disk space is low. Only files git ignores are deleted.")
        }
    }
}

/// The rules as a list to edit (`cleanup-rules`): Return saves, Escape cancels. Rules and wording: Client `CleanupRulesModel`.
struct CleanupRulesSheet: View {
    @Bindable var model: CleanupRulesModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Cleanup Rules").font(.headline)
            Text(verbatim: model.explanation)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            rules.disabled(model.isSaving)
            if let skipped = model.skippedText {
                Text(verbatim: skipped)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("cleanup-rules-skipped")
            }
            if let problem = model.problem ?? model.failure.map({ ErrorMessage.text(for: $0) }) {
                Text(verbatim: problem)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cleanup-rules-problem")
                    .id(problem)
            }
            HStack {
                Button("Add Rule") { model.add() }
                    .disabled(!model.canAdd || model.isSaving)
                    .accessibilityIdentifier("cleanup-rules-add")
                Spacer()
                Button("Cancel") { close() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("cleanup-rules-cancel")
                Button("Save") { Task { if await model.save() { close() } } }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("cleanup-rules-save")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 560)
        .interactiveDismissDisabled(model.isSaving)
        .task { await model.loadSkipped() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("cleanup-rules")
    }

    @ViewBuilder private var rules: some View {
        if model.rows.isEmpty {
            Text("No rules. Percolator cleans up nothing of this project’s own.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cleanup-rules-empty")
        } else {
            ScrollView {
                Grid(alignment: .leading, horizontalSpacing: Spacing.m, verticalSpacing: Spacing.s) {
                    GridRow {
                        Text("Path")
                        Text("Keep")
                        Text("Older Than (Days)")
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    ForEach(Array($model.rows.enumerated()), id: \.element.id) { index, row in
                        GridRow {
                            TextField("Path", text: row.glob, prompt: Text(verbatim: "build/reports/*"))
                                .font(.body.monospaced())
                                .accessibilityIdentifier("cleanup-rule-glob-\(index)")
                            TextField("Keep", text: row.keep, prompt: Text(verbatim: "5"))
                                .frame(width: 60)
                                .accessibilityIdentifier("cleanup-rule-keep-\(index)")
                            TextField("Older Than (Days)", text: row.olderThanDays, prompt: Text(verbatim: "14"))
                                .frame(width: 60)
                                .accessibilityIdentifier("cleanup-rule-days-\(index)")
                            Button("Remove Rule", systemImage: "minus.circle") { model.remove(row.wrappedValue.id) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Remove Rule")
                                .accessibilityIdentifier("cleanup-rule-remove-\(index)")
                        }
                    }
                }
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .padding(.trailing, Spacing.m)
                // Room for the focus ring, which the scroll view clips.
                .padding(Spacing.xs)
            }
            .frame(minHeight: 120, maxHeight: 320)
        }
    }
}
