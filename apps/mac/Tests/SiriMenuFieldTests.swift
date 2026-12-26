import AppKit
import Testing
@testable import Percolator_Dev

/// The hook is private API: a failure here after a macOS update means "Ask Siri" is back in every menu.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SiriMenuFieldTests {
    @Test func noMenuAsksForTheSiriField() throws {
        #expect(SiriMenuField.remove())
        let method = try #require(class_getInstanceMethod(NSMenu.self, SiriMenuField.selector))
        typealias Ask = @convention(c) (AnyObject, Selector) -> Bool
        let ask = unsafeBitCast(method_getImplementation(method), to: Ask.self)
        #expect(!ask(NSMenu(), SiriMenuField.selector))
    }
}
