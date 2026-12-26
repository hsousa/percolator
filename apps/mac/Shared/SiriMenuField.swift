import AppKit
import ObjectiveC

/// Keeps macOS 27's "Ask Siri" field out of the app's menus, SwiftUI's included. AppKit puts it on top of every context
/// menu and offers no public way out (Apple DTS, developer forums 842237), so this answers the private question each
/// `NSMenu` is asked before it opens. An AppKit without that method keeps its field; nothing else changes.
enum SiriMenuField {
    static let selector = Selector(("_assistantFieldShouldBeCreated"))

    /// Once per process, before the first menu opens. False when this AppKit has no such method.
    @discardableResult
    static func remove() -> Bool {
        guard let method = class_getInstanceMethod(NSMenu.self, selector),
              method_getTypeEncoding(method).map({ String(cString: $0) })?.hasPrefix("B") == true else { return false }
        let never: @convention(block) (AnyObject) -> Bool = { _ in false }
        method_setImplementation(method, imp_implementationWithBlock(never))
        return true
    }
}
