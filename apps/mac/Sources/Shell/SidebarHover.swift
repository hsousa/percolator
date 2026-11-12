import PercolatorProtocol

/// Which project header the pointer is over. A header's exit can arrive after the next header's enter, so leaving one
/// clears only that one.
struct SidebarHover: Equatable {
    private(set) var header: ProjectID?

    func isHovering(_ id: ProjectID) -> Bool { header == id }

    mutating func set(_ id: ProjectID, hovering: Bool) {
        if hovering {
            header = id
        } else if header == id {
            header = nil
        }
    }
}
