import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The toolbar's host button (#434): an icon with the system badge (the other hosts' waiting and unread sessions) that
/// opens the host list: a row per host, then New Space… (#1582), Pair a Host… and Manage Hosts…. Same model as the Mac footer's button.
struct HostPickerButton: View {
    let model: HostButtonModel
    let select: (HostRef) -> Void
    /// Nil: the shown host can't take a space now (not connected, an older daemon).
    let newSpace: (() -> Void)?
    let pair: () -> Void
    let manage: () -> Void

    @State private var showsPopover = false
    /// What a popover button asked for, run once the popover is gone (a sheet presented while it dismisses never shows).
    @State private var afterDismiss: (() -> Void)?

    var body: some View {
        Button {
            showsPopover = true
        } label: {
            Label("Hosts", systemImage: "desktopcomputer")
        }
        .badge(model.badgeCount)
        .accessibilityLabel("Switch Host")
        .accessibilityValue(model.title)
        .accessibilityIdentifier("host-button")
        .popover(isPresented: $showsPopover) {
            popover
                .presentationCompactAdaptation(.popover)
                .onDisappear {
                    afterDismiss?()
                    afterDismiss = nil
                }
        }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(model.rows) { row in
                Button {
                    showsPopover = false
                    select(row.ref)
                } label: {
                    HostPickerRow(row: row)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("host-row-\(row.name)")
                .accessibilityValue(row.isSelected ? "selected" : "")
                Divider()
            }
            if let newSpace {
                action("New Space…", systemImage: "square.stack", id: "host-new-space") { newSpace() }
                Divider()
            }
            action("Pair a Host…", systemImage: "qrcode.viewfinder", id: "host-add") { pair() }
            Divider()
            action("Manage Hosts…", systemImage: "gearshape", id: "host-manage") { manage() }
        }
        .frame(minWidth: 280)
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("host-popover")
    }

    private func action(_ title: LocalizedStringKey, systemImage: String, id: String, perform: @escaping () -> Void) -> some View {
        Button {
            afterDismiss = perform
            showsPopover = false
        } label: {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, Spacing.l)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .accessibilityIdentifier(id)
    }
}

private struct HostPickerRow: View {
    let row: HostButtonModel.Row

    var body: some View {
        HStack(spacing: Spacing.m) {
            Circle().fill(row.dot.color).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: row.name).fontWeight(row.isSelected ? .semibold : .regular)
                if let caption = row.caption {
                    Text(caption).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: Spacing.l)
            count(row.waiting, color: .statusWaiting)
            count(row.unread, color: .accentColor)
            Image(systemName: "checkmark")
                .fontWeight(.semibold)
                .foregroundStyle(.tint)
                .opacity(row.isSelected ? 1 : 0)
        }
        .frame(minHeight: 52)
        .padding(.horizontal, Spacing.l)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func count(_ value: Int, color: Color) -> some View {
        if value > 0 {
            Text(verbatim: "\(value)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, 1)
                .background(color, in: Capsule())
        }
    }

    private var label: String {
        var parts = [row.name, row.caption ?? row.dot.label]
        if row.waiting > 0 { parts.append(String(localized: "\(row.waiting) waiting")) }
        if row.unread > 0 { parts.append(String(localized: "\(row.unread) unread")) }
        return parts.joined(separator: ", ")
    }
}
