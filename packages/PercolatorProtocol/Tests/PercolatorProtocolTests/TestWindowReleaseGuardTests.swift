import Foundation
import Testing

/// Every window a test builds in code sets `isReleasedWhenClosed = false` (#882). An `NSWindow` made in code defaults to
/// `true`: `close()` then releases it once more on top of ARC's release, and the next autorelease-pool drain on the main
/// queue sends `release` to the freed window, crashing the test host (xcodebuild relaunches it and the run still exits 0).
/// `NSPanel` defaults to `false`; it is held to the same rule so no test depends on which class it builds. Covers
/// `NSWindow(`, `NSPanel(` and any test class subclassing them (any scanned file). Each construction must be bound to a
/// name (`let x =`, `let x: T =`, `x =`, `self.x =`), and `x.isReleasedWhenClosed = false` (or `self.x.`) must follow
/// before `x` is declared or bound to a window again.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct TestWindowReleaseGuardTests {
    typealias Token = SuiteTimeLimitGuardTests.Token

    static let windowTypes: Set<Substring> = ["NSWindow", "NSPanel"]

    enum Finding: Equatable {
        /// Built without a name to set the flag on.
        case unbound(line: Int)
        /// Bound to `name`, never set `isReleasedWhenClosed = false`.
        case released(name: String, line: Int)
    }

    static func text(_ tokens: [Token], _ index: Int) -> Substring? {
        tokens.indices.contains(index) ? tokens[index].text : nil
    }

    static func scan(_ source: String) -> [Token] {
        SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
    }

    /// The classes whose constructions need the flag: `NSWindow`, `NSPanel` and every class in `files` subclassing one of
    /// them (transitively), except a class whose own body sets `isReleasedWhenClosed = false` (Support `TestWindow`, #883)
    /// and its subclasses.
    static func windowClasses(in files: [[Token]]) -> Set<Substring> {
        var declared: [(name: Substring, superclass: Substring, setsFlag: Bool)] = []
        for tokens in files {
            for index in tokens.indices where tokens[index].text == "class" && text(tokens, index + 2) == ":" {
                guard let name = text(tokens, index + 1), let superclass = text(tokens, index + 3),
                      let open = tokens[(index + 3)...].firstIndex(where: { $0.text == "{" }) else { continue }
                let end = BlockingIOGuardTests.closing(tokens, from: open)
                let setsFlag = (open..<end).contains { at in
                    tokens[at].text == "isReleasedWhenClosed" && text(tokens, at + 1) == "=" && text(tokens, at + 2) == "false"
                        && (text(tokens, at - 1) != "." || text(tokens, at - 2) == "self")
                }
                declared.append((name, superclass, setsFlag))
            }
        }
        var classes = windowTypes
        var grew = true
        while grew {
            grew = false
            for entry in declared where !entry.setsFlag && classes.contains(entry.superclass) && !classes.contains(entry.name) {
                classes.insert(entry.name)
                grew = true
            }
        }
        return classes
    }

    /// The name a construction at `index` is bound to: `x = T(`, `self.x = T(`, `let x: U = T(` / `let x: U? = T(`.
    static func boundName(_ tokens: [Token], constructionAt index: Int) -> Substring? {
        guard text(tokens, index - 1) == "=" else { return nil }
        func isName(_ text: Substring?) -> Bool { text?.first.map { $0.isLetter || $0 == "_" } ?? false }
        // Annotated: `name : Type [?|!] =`.
        for colon in [index - 3, index - 4] where text(tokens, colon) == ":" && isName(text(tokens, colon - 1)) {
            return text(tokens, colon - 1)
        }
        return isName(text(tokens, index - 2)) ? text(tokens, index - 2) : nil
    }

    static func findings(in source: String, windowClasses classes: Set<Substring>? = nil) -> [Finding] {
        let tokens = scan(source)
        return findings(in: tokens, windowClasses: classes ?? windowClasses(in: [tokens]))
    }

    static func findings(in tokens: [Token], windowClasses classes: Set<Substring>) -> [Finding] {
        // Each construction -> the name it is bound to (nil = unbound).
        let constructions: [(index: Int, name: Substring?)] = tokens.indices.compactMap { index in
            guard classes.contains(tokens[index].text), text(tokens, index + 1) == "(", text(tokens, index - 1) != "." else {
                return nil
            }
            return (index, boundName(tokens, constructionAt: index))
        }
        return constructions.enumerated().compactMap { position, construction in
            let line = tokens[construction.index].line
            guard let name = construction.name else { return .unbound(line: line) }
            // Until the name is declared again (`let|var name`) or bound to the next window.
            let redeclared = tokens[(construction.index + 1)...].indices.first { index in
                tokens[index].text == name && ["let", "var"].contains(text(tokens, index - 1))
            }
            let rebound = constructions[(position + 1)...].first { $0.name == name }?.index
            let end = [redeclared, rebound].compactMap { $0 }.min() ?? tokens.count
            let sets = (construction.index..<end).contains { index in
                guard tokens[index].text == name, text(tokens, index + 1) == ".", text(tokens, index + 2) == "isReleasedWhenClosed",
                      text(tokens, index + 3) == "=", text(tokens, index + 4) == "false" else { return false }
                // `name.` or `self.name.`, never another value's `other.name.`.
                return text(tokens, index - 1) != "." || text(tokens, index - 2) == "self"
            }
            return sets ? nil : .released(name: String(name), line: line)
        }
    }

    /// `apps/mac/Tests` and every `packages/*/Tests`.
    static func testDirectories() throws -> [URL] {
        let packages = LayeringGuardTests.repo.appending(path: "packages", directoryHint: .isDirectory)
        let names = try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted()
        let packageTests = names.map { packages.appending(path: "\($0)/Tests", directoryHint: .isDirectory) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        return [LayeringGuardTests.repo.appending(path: "apps/mac/Tests", directoryHint: .isDirectory)] + packageTests
    }

    // MARK: - The repo

    @Test func everyTestWindowStaysAliveAfterClose() throws {
        var files: [(relative: String, tokens: [Token], buildsWindow: Bool)] = []
        for directory in try Self.testDirectories() {
            for file in LayeringGuardTests.swiftFiles(under: directory).sorted(by: { $0.path < $1.path }) {
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count).trimmingPrefix("/"))
                let source = try String(contentsOf: file, encoding: .utf8)
                files.append((relative, Self.scan(source), source.contains("NSWindow(")))
            }
        }
        let classes = Self.windowClasses(in: files.map(\.tokens))
        var problems: [String] = []
        for file in files {
            for finding in Self.findings(in: file.tokens, windowClasses: classes) {
                switch finding {
                case let .unbound(line):
                    problems.append("\(file.relative):\(line): window built without a name to set isReleasedWhenClosed on")
                case let .released(name, line):
                    problems.append("\(file.relative):\(line): \(name).isReleasedWhenClosed = false missing")
                }
            }
        }
        let windowFiles = files.count(where: \.buildsWindow)
        #expect(files.count > 300, "scanned only \(files.count) test files: wrong repo root?")
        #expect(windowFiles > 40, "only \(windowFiles) files build windows: the guard no longer sees them")
        #expect(!classes.contains("TestWindow"), "Support TestWindow sets the flag in its init: building one needs nothing")
        #expect(problems.isEmpty, """
            A test window built in code is released by close() on top of ARC's release; the next autorelease-pool drain \
            crashes the test host (#882). Set `isReleasedWhenClosed = false` right after building it:
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        """
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        """,
        """
        let panel = NSPanel()
        defer { panel.close() }
        panel.isReleasedWhenClosed = false
        """,
        // Assigned to a stored property.
        """
        self.window = NSWindow(contentRect: rect, styleMask: [], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        """,
        // Not constructions.
        "let controller = NSWindowController(window: nil)\nlet w: NSWindow? = view.window\nlet t = NSWindow.self",
        // In a comment or string.
        "// let window = NSWindow()\nlet s = \"NSPanel(\"",
    ])
    func keptWindowsPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func aWindowLeftReleasedWhenClosedIsFlagged() {
        let source = """
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            defer { window.close() }
            """
        #expect(Self.findings(in: source) == [.released(name: "window", line: 1)])
    }

    @Test func setToTrueIsFlagged() {
        #expect(Self.findings(in: "let window = NSWindow()\nwindow.isReleasedWhenClosed = true")
            == [.released(name: "window", line: 1)])
    }

    @Test func anUnboundWindowIsFlagged() {
        let source = """
            func makeWindow() -> NSWindow {
                NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
            }
            """
        #expect(Self.findings(in: source) == [.unbound(line: 2)])
    }

    /// A second window bound to the same name needs its own flag: the first one's doesn't cover it.
    @Test func eachWindowOfAReusedNameNeedsItsOwnFlag() {
        let source = """
            let window = NSWindow()
            window.isReleasedWhenClosed = false
            do {
                let window = NSWindow()
                window.close()
            }
            """
        #expect(Self.findings(in: source) == [.released(name: "window", line: 4)])
    }

    /// A test subclass (declared in this file or another) is a window too, and so is its subclass.
    @Test func subclassesAreWindows() {
        let declaration = Self.scan("final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true } }")
        let deeper = Self.scan("class Keyed: KeyWindow {}")
        let use = "let window = KeyWindow(contentRect: .zero, styleMask: [], backing: .buffered, defer: true)\nlet k = Keyed()"
        let classes = Self.windowClasses(in: [declaration, deeper, Self.scan(use)])
        #expect(classes.isSuperset(of: ["NSWindow", "NSPanel", "KeyWindow", "Keyed"]))
        #expect(Self.findings(in: use, windowClasses: classes) == [.released(name: "window", line: 1), .released(name: "k", line: 2)])
        #expect(Self.findings(in: use).isEmpty, "KeyWindow is declared elsewhere: not a window to this file alone")
        #expect(Self.findings(in: "final class KeyWindow: NSWindow {}\nlet window = KeyWindow()") == [.released(name: "window", line: 2)])
    }

    /// A class setting the flag in its own body (Support `TestWindow`) keeps every window of it and its subclasses.
    @Test func aClassSettingTheFlagItselfNeedsNothing() {
        let support = Self.scan("""
            class TestWindow: NSWindow {
                init(size: NSSize) {
                    super.init(contentRect: .zero, styleMask: [], backing: .buffered, defer: false)
                    isReleasedWhenClosed = false
                }
            }
            """)
        let keyed = Self.scan("final class KeyWindow: TestWindow { var keyState = true }")
        let classes = Self.windowClasses(in: [support, keyed])
        #expect(!classes.contains("TestWindow") && !classes.contains("KeyWindow"))
        #expect(Self.findings(in: "let a = TestWindow(size: .zero)\nlet b = KeyWindow(size: .zero)", windowClasses: classes).isEmpty)
        // Setting it on another value in the body doesn't count.
        let other = Self.scan("class Host: NSWindow { func f() { child.isReleasedWhenClosed = false } }")
        #expect(Self.windowClasses(in: [other]).contains("Host"))
    }

    @Test func anAnnotatedBindingIsNamedByItsVariable() {
        #expect(Self.findings(in: "let window: NSWindow = NSWindow()\nwindow.isReleasedWhenClosed = false").isEmpty)
        #expect(Self.findings(in: "var window: NSWindow? = NSWindow()\nwindow?.close()") == [.released(name: "window", line: 1)])
        #expect(Self.findings(in: "let window: NSWindow! = NSWindow()\nwindow.isReleasedWhenClosed = false").isEmpty)
    }

    /// A later same-named value (another function's `let window = controller.window!`) or another value's property
    /// (`other.window`) setting the flag doesn't cover this window.
    @Test func onlyThisWindowsFlagCounts() {
        let redeclared = """
            func a() { let window = NSWindow(); window.close() }
            func b() { let window = controller.window!; window.isReleasedWhenClosed = false }
            """
        #expect(Self.findings(in: redeclared) == [.released(name: "window", line: 1)])
        #expect(Self.findings(in: "let window = NSWindow()\nother.window.isReleasedWhenClosed = false")
            == [.released(name: "window", line: 1)])
        #expect(Self.findings(in: "self.window = NSWindow()\nself.window.isReleasedWhenClosed = false").isEmpty)
    }

    /// Another window's flag doesn't count.
    @Test func anotherNamesFlagDoesNotCount() {
        let source = "let window = NSWindow()\nlet other = NSWindow()\nother.isReleasedWhenClosed = false"
        #expect(Self.findings(in: source) == [.released(name: "window", line: 1)])
    }
}
