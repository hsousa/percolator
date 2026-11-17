#if os(macOS)
import SwiftUI

/// What a drawn row's strip shows (#739): whether its toolbar is shown and, laid out on it, each button and the sent
/// time with its accessibility label, value and hint. The table overlay's `MessageStrip` reports it to its row's cell,
/// whose accessibility elements mirror it (elements in the overlay's own hosting view are never hittable for XCUITest).
struct MessageStripReport: Equatable {
    struct Item: Equatable {
        enum Role: Equatable {
            /// A toolbar button running the row's action `actionID`.
            case button(actionID: String, isEnabled: Bool)
            case text
        }

        /// Its accessibility id (`message-action-<id>-<row>`, `message-time-<row>`).
        let id: String
        let role: Role
        /// Where it is on the strip (`MessageStrip.space`, top-left origin).
        var frame: CGRect = .zero
        let label: String
        let value: String
        var hint = ""

        func placed(at frame: CGRect) -> Item {
            var item = self
            item.frame = frame
            return item
        }
    }

    var isShown = false
    var items: [Item] = []
}

/// Where the table overlay's strips report (a reference: a closure in the environment would invalidate every reader).
@MainActor final class MessageStripReporter {
    let report: @MainActor (_ rowID: String, MessageStripReport) -> Void

    init(_ report: @escaping @MainActor (_ rowID: String, MessageStripReport) -> Void) { self.report = report }
}

extension EnvironmentValues {
    /// Set by the table overlay: each `MessageStrip` reports what it shows (hosted rows: nil, no reports).
    @Entry var messageStripReporter: MessageStripReporter?
}

/// The items of a strip, in toolbar order.
struct MessageStripItemsKey: PreferenceKey {
    static let defaultValue: [MessageStripReport.Item] = []

    static func reduce(value: inout [MessageStripReport.Item], nextValue: () -> [MessageStripReport.Item]) {
        value += nextValue()
    }
}

extension View {
    /// Reports `item` at this view's frame on its strip, while the strip reports (the table overlay's).
    func messageStripItem(_ item: MessageStripReport.Item) -> some View { modifier(MessageStripItemReport(item: item)) }
}

private struct MessageStripItemReport: ViewModifier {
    let item: MessageStripReport.Item
    @Environment(\.messageStripReporter) private var reporter

    func body(content: Content) -> some View {
        content.background {
            if reporter != nil {
                GeometryReader { proxy in
                    Color.clear.preference(key: MessageStripItemsKey.self,
                                           value: [item.placed(at: proxy.frame(in: .named(MessageStrip.space)))])
                }
            }
        }
    }
}
#endif
