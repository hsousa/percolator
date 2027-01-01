import Foundation
import PercolatorProtocol
import SwiftUI

/// What a folder that is risky as a project says (#544): what it is, and what that means. Pure; THE wording for Add
/// Project, the location picker, and the forms and agent requests that place a project.
public struct FolderRiskText: Equatable, Sendable {
    public let title: String
    public let consequence: String
    public let systemImage: String

    /// Nil for a risk this build doesn't know.
    public init?(_ risk: FolderRisk) {
        switch risk {
        case .home:
            title = String(localized: "This is the whole home folder.", bundle: #bundle)
            consequence = Self.everythingInIt
            systemImage = "exclamationmark.triangle"
        case .aboveHome:
            title = String(localized: "This folder contains the home folder.", bundle: #bundle)
            consequence = Self.everythingInIt
            systemImage = "exclamationmark.triangle"
        case .iCloud:
            title = String(localized: "This folder syncs with iCloud.", bundle: #bundle)
            consequence = String(
                localized: "Agents’ edits are uploaded as they work, and syncing can cause conflicts or slow builds.", bundle: #bundle)
            systemImage = "exclamationmark.icloud"
        case .unknown:
            return nil
        }
    }

    private static var everythingInIt: String {
        String(
            localized: "Agents in this project could read and change everything in it, including other projects and private files.", bundle: #bundle)
    }
}

/// `FolderRiskText` over a form's footer. Warns only: whatever it is about stays one click.
struct FolderRiskNote: View {
    let text: FolderRiskText
    let accessibilityID: String

    /// Nil when there is nothing to warn about.
    init?(risk: FolderRisk?, accessibilityID: String) {
        guard let text = risk.flatMap(FolderRiskText.init) else { return nil }
        self.text = text
        self.accessibilityID = accessibilityID
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
            Image(systemName: text.systemImage).foregroundStyle(.statusWaitingText)
            Text("\(Text(verbatim: text.title).fontWeight(.semibold)) \(Text(verbatim: text.consequence).foregroundStyle(.secondary))")
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        // One element with a spelled-out label, so its id and text are on the same one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(text.title) \(text.consequence)"))
        .accessibilityAddTraits(.isStaticText)
        .accessibilityIdentifier(accessibilityID)
        .transition(.opacity)
    }
}
