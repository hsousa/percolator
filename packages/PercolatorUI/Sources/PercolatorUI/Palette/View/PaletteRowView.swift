import PercolatorClient
import SwiftUI

/// One row: symbol, title with the matched characters emphasised (or a transcript hit's line over who said it), subtitle,
/// its host when the palette spans hosts, the current pick's check, its command's shortcut and, on touch, a chevron when it
/// opens a page.
public struct PaletteRowView: View {
    let row: PaletteRow
    let selected: Bool
    let showsHost: Bool
    let hostName: String?
    @Environment(\.paletteGeometry) private var geometry

    public init(row: PaletteRow, selected: Bool, showsHost: Bool, hostName: String?) {
        self.row = row
        self.selected = selected
        self.showsHost = showsHost
        self.hostName = hostName
    }

    public var body: some View {
        HStack(spacing: Spacing.m) {
            if let mark = row.item.projectMark {
                PaletteProjectMarkView(mark: mark, size: geometry.symbolWidth - 2).frame(width: geometry.symbolWidth)
            } else if let symbol = row.item.symbol {
                Image(systemName: symbol).frame(width: geometry.symbolWidth)
            }
            if let snippet = row.item.snippet {
                // A transcript hit: its matched line over who said it and where.
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(PaletteRowText.emphasised(snippet)).lineLimit(1)
                    if let subtitle = row.item.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else {
                Text(PaletteRowText.emphasised(row.item.title, offsets: row.match.offsets))
                    .lineLimit(1)
                if let subtitle = row.item.subtitle {
                    Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if showsHost, let hostName {
                Text(hostName).font(.caption).foregroundStyle(.secondary)
            }
            if row.item.isChecked {
                Image(systemName: "checkmark").accessibilityHidden(true)  // the row's value carries it
            }
            if let shortcut = row.item.shortcut {
                PaletteKeycaps(keys: shortcut).accessibilityHidden(true)  // the row's value carries it
            }
            if geometry.showsChevron(for: row.item) {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, geometry.rowHorizontalPadding)
        .padding(.vertical, geometry.rowVerticalPadding)
        .frame(minHeight: geometry.rowMinHeight)
        .background(selected ? Color.accentColor.opacity(0.2) : .clear,
                    in: RoundedRectangle(cornerRadius: geometry.selectionCornerRadius))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel([row.item.title, row.item.subtitle, showsHost ? hostName : nil].compactMap(\.self).joined(separator: ", "))
        .accessibilityValue(PaletteRowText.accessibilityValue(row.item))
        .accessibilityIdentifier("palette-row-\(row.id)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A row's text with what the query matched emphasised.
enum PaletteRowText {
    /// What VoiceOver says after a row's label: that it is the current pick (the selected trait is the keyboard
    /// highlight), then its shortcut.
    static func accessibilityValue(_ item: PaletteItem) -> String {
        [item.isChecked ? String(localized: "Current", bundle: #bundle) : nil, item.shortcut]
            .compactMap(\.self).joined(separator: ", ")
    }

    /// A transcript hit's line: matches bold on an accent wash.
    static func emphasised(_ snippet: PaletteSnippet) -> AttributedString {
        snippet.runs.reduce(into: AttributedString()) { result, run in
            var piece = AttributedString(run.text)
            if run.isMatch {
                piece.font = .body.bold()
                piece.backgroundColor = Color.accentColor.opacity(0.25)
            }
            result += piece
        }
    }

    /// A title: the characters at `offsets` bold.
    static func emphasised(_ title: String, offsets: [Int]) -> AttributedString {
        let marked = Set(offsets)
        var result = AttributedString()
        for (offset, character) in title.enumerated() {
            var piece = AttributedString(String(character))
            if marked.contains(offset) { piece.font = .body.bold() }
            result += piece
        }
        return result
    }
}

/// The palette's result list: the empty state, or its sections (titled; grouped cards on touch) of `PaletteRowView`s. A
/// tap selects the row and runs it (↵); on touch a long-press lists all its actions; the selection scrolls into view.
public struct PaletteResultsView: View {
    @Bindable var model: PaletteModel
    @Environment(\.paletteGeometry) private var geometry

    public init(model: PaletteModel) {
        self.model = model
    }

    public var body: some View {
        if model.rows.isEmpty {
            Text(model.query.isEmpty ? String(localized: "Type to search", bundle: #bundle)
                                     : String(localized: "No results", bundle: #bundle))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("palette-empty")
        } else {
            rowList
        }
    }

    private var rowList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(model.sections) { section in
                        if !section.section.title.isEmpty {
                            Text(section.section.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, geometry.sectionHeaderHorizontalPadding)
                                .padding(.top, geometry.sectionHeaderTopPadding)
                                .padding(.bottom, Spacing.xs)
                                .accessibilityIdentifier("palette-section-\(section.id)")
                        }
                        if geometry.groupsSections {
                            VStack(spacing: 0) {
                                ForEach(Array(section.rows.enumerated()), id: \.element.id) { index, row in
                                    if index > 0 { Divider().padding(.leading, geometry.rowHorizontalPadding) }
                                    rowView(row)
                                }
                            }
                            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: geometry.sectionCornerRadius))
                            .padding(.horizontal, geometry.sectionHorizontalInset)
                        } else {
                            ForEach(section.rows) { row in rowView(row) }
                        }
                    }
                }
                .padding(geometry.listPadding)
            }
            .onChange(of: model.selectedID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder private func rowView(_ row: PaletteRow) -> some View {
        let view = PaletteRowView(row: row, selected: row.id == model.selectedID, showsHost: model.hostScope == .all,
                                  hostName: hostName(row.item.host))
            .id(row.id)
            .onTapGesture {
                model.selectedID = row.id
                model.handle(.enter)
            }
        // Touch (#1082): tap = the first action, long-press = all of them. The Mac lists them with ⌘K.
        if geometry.rowActionsMenu {
            view.contextMenu {
                ForEach(row.item.actions) { action in
                    Button {
                        model.perform(action, of: row.item)
                    } label: {
                        if let symbol = action.symbol { Label(action.title, systemImage: symbol) } else { Text(action.title) }
                    }
                    .accessibilityIdentifier("palette-row-action-\(action.id)")
                }
            }
        } else {
            view
        }
    }

    private func hostName(_ ref: HostRef?) -> String? {
        ref.flatMap { ref in model.context.hosts.first { $0.ref == ref }?.name }
    }
}
