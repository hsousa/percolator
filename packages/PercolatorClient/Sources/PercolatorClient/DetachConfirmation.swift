import Foundation
import PercolatorProtocol

/// The question the person answers before a child session is detached from its parent (#704, ADR 0012), from the row
/// menu or a drag out of its run. One wording for both apps; no "don't ask again".
public struct DetachConfirmation: Equatable, Sendable {
    public let child: SessionID
    public let childName: String
    public let parentName: String
    /// Sidebar ops that put the child where it was dropped (or right after its parent's run for the menu); sent after
    /// the detach. Empty: it stays where the order has it.
    public let placement: [SidebarOp]

    public init(child: SessionID, childName: String, parentName: String, placement: [SidebarOp] = []) {
        self.child = child
        self.childName = childName
        self.parentName = parentName
        self.placement = placement
    }

    /// "Detach “<child>” from “<parent>”?"
    public var title: String { String(localized: "Detach “\(childName)” from “\(parentName)”?") }

    public var message: String {
        String(localized: """
        “\(parentName)” will no longer be told when this session finishes, gets blocked or needs you, and can't stop or \
        archive it. The session keeps running. This can't be undone.
        """)
    }

    /// The row menu's item: "Detach from “<parent>”".
    public static func menuTitle(parent: String) -> String { String(localized: "Detach from “\(parent)”") }

    /// The confirmation of detaching `row` from the section's run via the menu: it lands right after its parent's run.
    /// Nil for a row that is not a child with a live parent.
    public static func forMenu(
        row: SidebarModel.Row, in section: SidebarModel.ProjectSection, layout: SidebarLayout
    ) -> DetachConfirmation? {
        guard row.isNested, let parentName = row.parentName else { return nil }
        let placement = SidebarReorder.ops(
            moveSession: row.id, in: section.id, before: section.detachDestination(of: row.id), layout: layout
        )
        return DetachConfirmation(child: row.id, childName: row.name, parentName: parentName, placement: placement)
    }
}
