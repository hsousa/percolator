import PercolatorClient
import SwiftUI

/// The news scrolled out of the sidebar's view, above and below. Pure over one entry per list row.
public struct SidebarHiddenUpdates: Equatable, Sendable {
    /// Worst last.
    public enum Update: Int, Equatable, Sendable { case unread, needsInput }

    public struct Side: Equatable, Sendable {
        /// Hidden list rows with news on this side.
        public let count: Int
        /// One of them waits on an approval or a question.
        public let needsInput: Bool
        /// The nearest of them: where a click scrolls.
        public let target: Int
    }

    public let above: Side?
    public let below: Side?

    /// `visible` nil (not measured yet): nothing is claimed hidden.
    public init(updates: [Update?], visible: Range<Int>?) {
        guard let visible else {
            (above, below) = (nil, nil)
            return
        }
        func side(_ indices: [Int], nearest: ([Int]) -> Int?) -> Side? {
            let news = indices.filter { updates[$0] != nil }
            guard let target = nearest(news) else { return nil }
            return Side(count: news.count, needsInput: news.contains { updates[$0] == .needsInput }, target: target)
        }
        above = side(Array(updates.indices.prefix { $0 < visible.lowerBound }), nearest: \.last)
        below = side(updates.indices.filter { $0 >= visible.upperBound }, nearest: \.first)
    }

    /// Each list row's news (a list row may stack several rows). A collapsed header or parent carries what it hides;
    /// a collapsed group only its pending requests (`GroupHeader.attentionCount`).
    public static func updates(for listRows: [[SidebarRow]], in model: SidebarModel) -> [Update?] {
        let sections = Dictionary(model.sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func update(_ row: SidebarModel.Row) -> Update? {
            row.pending != nil ? .needsInput : row.badge == .unread ? .unread : nil
        }
        func worst(_ updates: [Update?]) -> Update? {
            updates.compactMap { $0 }.max { $0.rawValue < $1.rawValue }
        }
        func news(of row: SidebarRow) -> Update? {
            switch row {
            case .group(let header):
                return header.isCollapsed && header.attentionCount > 0 ? .needsInput : nil
            case .project(let section):
                return section.isCollapsed ? worst(section.rows.map(update)) : nil
            case .session(let session, let project, _, _, _):
                guard session.childrenCollapsed else { return update(session) }
                let children = sections[project]?.rows.filter { $0.isNested && $0.parentID == session.id } ?? []
                return worst(([session] + children).map(update))
            }
        }
        return listRows.map { worst($0.map(news)) }
    }
}

/// The sidebar's twin of the transcript's jump pill: an arrow towards the hidden rows and what waits there.
public struct SidebarUpdatesPill: View {
    private let side: SidebarHiddenUpdates.Side
    private let edge: VerticalEdge
    private let action: () -> Void

    public init(side: SidebarHiddenUpdates.Side, edge: VerticalEdge, action: @escaping () -> Void) {
        self.side = side
        self.edge = edge
        self.action = action
    }

    private var title: String {
        side.needsInput
            ? String(localized: "Needs your input", bundle: #bundle)
            : String(localized: "\(side.count) new", bundle: #bundle)
    }

    private var arrow: String { edge == .top ? "arrow.up" : "arrow.down" }

    public var body: some View {
        Group {
            if side.needsInput {
                Button(action: action) {
                    HStack(spacing: Spacing.s) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.statusWaiting)
                        Text(verbatim: title)
                        Image(systemName: arrow)
                    }
                }
                .buttonStyle(.bordered)
            } else {
                Button(action: action) {
                    Label { Text(verbatim: title) } icon: { Image(systemName: arrow) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .controlSize(.small).clipShape(.capsule)
        .background { Capsule().fill(.ultraThinMaterial).shadow(color: .black.opacity(0.15), radius: 4, y: 1) }
        .accessibilityIdentifier(edge == .top ? "sidebar-updates-above" : "sidebar-updates-below")
    }
}
