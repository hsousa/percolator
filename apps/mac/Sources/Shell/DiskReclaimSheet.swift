import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Disk section's Reclaim sheet (#805): the dry run's candidates with sizes and checkboxes, the chosen total, and one
/// `disk.reclaim` run. Rules and wording: Client `DiskReclaimModel`. Return reclaims (Done once finished), Escape
/// closes; neither closes while a run is in flight (closing wouldn't stop it, and its result would go unseen).
struct DiskReclaimSheet: View {
    let model: DiskReclaimModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Reclaim Disk Space").font(.headline)
            content
            HStack {
                Spacer()
                if model.phase == .done {
                    Button("Done") { close() }
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("disk-reclaim-close")
                    // Escape closes too: a button holds one shortcut.
                    Button("Close") { close() }
                        .keyboardShortcut(.cancelAction)
                        .frame(width: 0, height: 0)
                        .opacity(0)
                        .accessibilityHidden(true)
                } else {
                    Button("Cancel") { close() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.phase == .reclaiming)
                        .accessibilityIdentifier("disk-reclaim-cancel")
                    Button(model.phase == .ready || model.phase == .reclaiming ? model.totalText : String(localized: "Reclaim")) {
                        Task { await model.reclaim() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canReclaim)
                    .accessibilityIdentifier("disk-reclaim-confirm")
                }
            }
        }
        .padding(Spacing.xl)
        .frame(width: 520)
        .interactiveDismissDisabled(model.phase == .reclaiming)
        .task { await model.load() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("disk-reclaim")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            HStack(spacing: Spacing.m) {
                ProgressView().controlSize(.small)
                Text("Measuring what can go…")
            }
            .accessibilityIdentifier("disk-reclaim-loading")
        case .failed:
            Text(verbatim: model.failure.map { ErrorMessage.text(for: $0) } ?? "")
                .foregroundStyle(.statusError)
                .accessibilityIdentifier("disk-reclaim-error")
            Button("Try Again") { Task { await model.load() } }
                .accessibilityIdentifier("disk-reclaim-retry")
        case .nothing:
            Text("Nothing to reclaim right now. Worktrees and simulators in use are never touched.")
                .accessibilityIdentifier("disk-reclaim-nothing")
        case .ready, .reclaiming:
            Text("""
                Checked items are deleted. Free worktrees, build output of worktrees in use, simulator caches and VM images \
                are left unchecked: the next build or launch starts cold, and a deleted VM image has to be built again.
                """)
                .foregroundStyle(.secondary)
            List(Array(model.rows.enumerated()), id: \.element.id) { index, row in
                Toggle(isOn: Binding(get: { model.isSelected(row.item) }, set: { _ in model.toggle(row.item) })) {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text(verbatim: row.title)
                            Text(verbatim: row.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(verbatim: row.bytesText).monospacedDigit()
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(model.phase != .ready)
                // Kind plus the row's place among rows of that kind: two free worktrees never share an id.
                .accessibilityIdentifier("disk-reclaim-item-\(row.item.kind.rawValue)-\(model.rows[..<index].count { $0.item.kind == row.item.kind })")
            }
            .frame(minHeight: 160)
            if model.phase == .reclaiming {
                HStack(spacing: Spacing.m) {
                    ProgressView().controlSize(.small)
                    Text("Reclaiming…")
                }
                .accessibilityIdentifier("disk-reclaim-running")
            }
            if let failure = model.failure {
                Text(verbatim: ErrorMessage.text(for: failure))
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("disk-reclaim-error")
            }
        case .done:
            Text(verbatim: model.doneText ?? "")
                .accessibilityIdentifier("disk-reclaim-done")
        }
    }
}
