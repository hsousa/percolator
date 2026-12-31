import PercolatorProtocol
import SwiftUI

/// A detail's titled group of entries (#1661, spec "Detail"): heading, note, then a card per entry.
struct PanelDetailSectionView: View {
    let section: PanelDetailSection
    let runner: PanelActionRunner

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if let title = section.title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            if let note = section.note {
                Text(note).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if PanelListRules.buildsLazily(entries: section.entries.count) {
                LazyVStack(alignment: .leading, spacing: Spacing.m) { entries }
            } else {
                entries
            }
        }
        .padding(.top, Spacing.m)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.detailSection(section.id))
    }

    private var entries: some View {
        ForEach(section.entries) { PanelDetailEntryView(entry: $0, runner: runner) }
    }
}

/// An entry's card: icon, title and date on a line, its badges, then its text.
private struct PanelDetailEntryView: View {
    let entry: PanelDetailEntry
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                if let icon = entry.icon { PanelIconView(icon: icon) }
                Text(entry.title).fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Spacing.s)
                if let date = entry.date {
                    Text(PanelText.absolute(date)).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
            .accessibilityElement(children: .combine)
            if let badges = entry.badges, !badges.isEmpty { PanelBadges(badges: badges) }
            if let text = entry.text, !text.isEmpty {
                PanelParagraph(text: text, markdown: entry.markdown == true, monospaced: entry.monospaced == true, runner: runner)
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { RoundedRectangle(cornerRadius: geometry.cardCornerRadius).strokeBorder(.separator) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(PanelIDs.detailEntry(entry.id))
    }
}

/// A detail's or an entry's text: Markdown, monospaced scrolling sideways on a fill, or plain.
struct PanelParagraph: View {
    let text: String
    let markdown: Bool
    let monospaced: Bool
    let runner: PanelActionRunner
    @Environment(\.panelGeometry) private var geometry

    var body: some View {
        if markdown {
            // Raw HTML but `<img>` stays text; images load by ADR 0071. A link opens through the daemon, never the system.
            PanelMarkdown(text: text)
                .environment(\.panelImageRunner, runner)
                .environment(\.openURL, OpenURLAction { url in
                    runner.openLink(url)
                    return .handled
                })
        } else if monospaced {
            ScrollView(.horizontal) {
                Text(text).font(.body.monospaced()).fixedSize().textSelection(.enabled).padding(Spacing.m)
            }
            .background(.quinary, in: RoundedRectangle(cornerRadius: geometry.cardCornerRadius))
        } else {
            PanelStepped(length: text.utf8.count) {
                Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
