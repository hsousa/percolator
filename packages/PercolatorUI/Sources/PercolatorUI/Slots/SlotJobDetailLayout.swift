import CoreGraphics
import Foundation

/// How `SlotJobDetailView` arranges a job (#708): events beside the metrics and output where both fit (the Mac window
/// and popover, an iPad sheet), else stacked with an Output | Events switch over the remaining height (iPhone). Pure.
public enum SlotJobDetailLayout: Equatable, Sendable {
    case split, stacked

    /// The narrowest output column worth showing beside the events.
    static let minOutputWidth: CGFloat = 320

    /// `width` 0 = not measured yet: split.
    public init(width: CGFloat) {
        self = width == 0 || width >= ContentWidth.slotJobEvents + Self.minOutputWidth ? .split : .stacked
    }

    /// What the stacked layout's switch shows below the metrics.
    public enum Pane: String, CaseIterable, Hashable, Sendable {
        case output, events

        public var title: String {
            switch self {
            case .output: String(localized: "Output", bundle: #bundle)
            case .events: String(localized: "Events", bundle: #bundle)
            }
        }
    }
}
