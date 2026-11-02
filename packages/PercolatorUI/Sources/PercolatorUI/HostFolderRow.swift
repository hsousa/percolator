import PercolatorProtocol
import SwiftUI

/// A folder in Add Project's browser: repo and config badges, or "In Percolator" for a folder that is already a project
/// (greyed: it can't be added again). Shared with iOS.
public struct HostFolderRow: View {
    let entry: HostEntry

    public init(entry: HostEntry) {
        self.entry = entry
    }

    public var body: some View {
        if entry.unreadable {
            content.help(String(localized: "Percolator can't read this folder. Check its permissions, or allow Percolator in System Settings > Privacy & Security on that Mac."))
        } else {
            content
        }
    }

    private var content: some View {
        HStack(spacing: 8) {
            Image(systemName: entry.unreadable ? "lock.fill" : "folder.fill")
                .foregroundStyle(entry.projectID == nil && !entry.unreadable ? Color.accentColor : Color.secondary)
            Text(entry.name)
                .lineLimit(1)
                .truncationMode(.middle)
                // Separators start at the name on every row; otherwise a row with the "In Percolator" label inset
                // its separator to that label.
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                .foregroundStyle(entry.projectID == nil && !entry.unreadable ? Color.primary : Color.secondary)
            Spacer(minLength: 8)
            if entry.projectID != nil {
                Label("In Percolator", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            } else {
                if entry.isRepo { badge("git") }
                if entry.hasConfig { badge(".percolator.json") }
            }
        }
        // One element with a spelled-out label: `.combine` left a List row's label empty on macOS.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [entry.name]
        if entry.unreadable { parts.append(String(localized: "Can't be read")) }
        if entry.projectID != nil {
            parts.append(String(localized: "In Percolator"))
        } else {
            if entry.isRepo { parts.append(String(localized: "Git repository")) }
            if entry.hasConfig { parts.append(String(localized: "Has .percolator.json")) }
        }
        return parts.joined(separator: ", ")
    }

    private func badge(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2.monospaced())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(.quaternary, in: Capsule())
    }
}
