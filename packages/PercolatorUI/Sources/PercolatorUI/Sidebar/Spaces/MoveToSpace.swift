import CoreGraphics
import CoreTransferable
import Foundation
import PercolatorClient
import PercolatorProtocol

/// The Move to Space submenu of a project or a group (#1580): every space, the one it is in checked. Pure. Works under
/// any sort (it appends to the space).
public struct MoveToSpaceMenu: Equatable {
    public struct Item: Equatable, Identifiable {
        public let id: SpaceID
        public let name: String
        public let isCurrent: Bool
    }

    /// Empty with fewer than two spaces, or for a row that has none (a session, one that is gone): no submenu.
    public let items: [Item]

    public init(moving row: SidebarRowID, in layout: SidebarLayout) {
        guard layout.spaces.count > 1, let current = Self.space(of: row, in: layout) else {
            items = []
            return
        }
        items = layout.spaces.map { Item(id: $0.id, name: $0.name, isCurrent: $0.id == current) }
    }

    /// Moves `row` to the end of `space`; [] when it is there already, or for a session.
    public static func ops(moving row: SidebarRowID, to space: SpaceID, in layout: SidebarLayout) -> [SidebarOp] {
        switch row {
        case .project(let id): SidebarReorder.ops(moveProject: id, toSpace: space, in: layout)
        case .group(let id): SidebarReorder.ops(moveGroup: id, toSpace: space, in: layout)
        case .session: []
        }
    }

    private static func space(of row: SidebarRowID, in layout: SidebarLayout) -> SpaceID? {
        switch row {
        case .project(let id): layout.space(containing: id)
        case .group(let id):
            layout.entries.first { if case .group(let group) = $0 { group.id == id } else { false } }.flatMap(layout.space(of:))
        case .session: nil
        }
    }
}

/// What the strip takes: one of its own icons, or a sidebar row (read from a `SidebarDragPayload`: the same content type,
/// so ONE drop destination takes both). The list can't read a dragged icon, so it refuses one.
public enum SpaceStripItem: Codable, Hashable, Sendable, Transferable {
    case space(SpaceID)
    case row(SidebarRowID)

    private enum CodingKeys: String, CodingKey { case space, id }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let space = try container.decodeIfPresent(SpaceID.self, forKey: .space) {
            self = .space(space)
        } else {
            self = .row(try container.decode(SidebarRowID.self, forKey: .id))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .space(let id): try container.encode(id, forKey: .space)
        case .row(let id): try container.encode(id, forKey: .id)
        }
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .percolatorSidebarItem)
    }
}

/// A drop on the strip (#1580). Pure: the view gives the pointer's x and the icons' frames in one space.
public enum SpaceStripDrop {
    public enum Target: Equatable, Sendable {
        /// The dragged project or group moves into this space.
        case into(SpaceID)
        /// The dragged icon goes before this one (nil: last).
        case before(SpaceID?)
    }

    /// Where `item` would land at `x`; nil where a drop does nothing. `visible` is the part of the strip that shows its
    /// icons: one scrolled out of it is no place, though its frame may lie under the New Space button.
    public static func target(_ item: SpaceStripItem, at x: CGFloat, frames: [SpaceID: CGRect], visible: CGRect, in layout: SidebarLayout) -> Target? {
        let target: Target?
        switch item {
        case .row:
            guard visible.minX <= x, x < visible.maxX else { return nil }
            target = layout.spaces.first { space in frames[space.id].map { $0.minX <= x && x < $0.maxX } ?? false }.map { .into($0.id) }
        case .space(let id):
            // Past the middle of an icon is after it; the dragged one is not a place. Past an end: beside the last in view.
            let x = min(max(x, visible.minX), visible.maxX)
            target = .before(layout.spaces.first { space in space.id != id && frames[space.id].map { x < $0.midX } ?? false }?.id)
        }
        return target.flatMap { ops(item, to: $0, in: layout).isEmpty ? nil : $0 }
    }

    /// An icon released over itself is a click that slipped (`SidebarDrop.slippedClick`): the space to show.
    public static func slippedClick(_ item: SpaceStripItem, at x: CGFloat, frames: [SpaceID: CGRect], visible: CGRect) -> SpaceID? {
        guard case .space(let id) = item, visible.minX <= x, x < visible.maxX, let frame = frames[id] else { return nil }
        return frame.minX <= x && x < frame.maxX ? id : nil
    }

    public static func ops(_ item: SpaceStripItem, to target: Target, in layout: SidebarLayout) -> [SidebarOp] {
        switch (item, target) {
        case (.row(let row), .into(let space)): MoveToSpaceMenu.ops(moving: row, to: space, in: layout)
        case (.space(let id), .before(let next)): SidebarReorder.ops(moveSpace: id, before: next, in: layout)
        default: []
        }
    }
}
