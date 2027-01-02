import PercolatorClient
import SwiftUI

/// Where the project's name or icon comes from, in its editor (#1729), with Use Automatic while it is the person's. Draws
/// nothing for a daemon that doesn't say. Ids: `project-<name|icon>-source`, `project-<name|icon>-automatic`.
public struct ProjectSourceLine: View {
    public enum Part: String, Sendable { case name, icon }

    private let part: Part
    private let source: ProjectIdentitySource?
    private let useAutomatic: () -> Void

    public init(_ part: Part, source: ProjectIdentitySource?, useAutomatic: @escaping () -> Void) {
        self.part = part
        self.source = source
        self.useAutomatic = useAutomatic
    }

    public var body: some View {
        if let source {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                Text(verbatim: source.text)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.leading)
                    .accessibilityIdentifier("project-\(part.rawValue)-source")
                if source.offersAutomatic {
                    Spacer(minLength: Spacing.s)
                    Button(action: useAutomatic) { Text("Use Automatic", bundle: #bundle) }
                        .linkButtonStyle()
                        .accessibilityLabel(part == .name
                            ? Text("Use Automatic Name", bundle: #bundle) : Text("Use Automatic Icon", bundle: #bundle))
                        .accessibilityIdentifier("project-\(part.rawValue)-automatic")
                }
            }
            .font(.caption)
        }
    }
}
