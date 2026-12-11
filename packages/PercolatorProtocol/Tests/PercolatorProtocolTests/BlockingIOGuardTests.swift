import Foundation
import Testing

/// Blocking file work in the daemon never runs on a cooperative-pool thread (#649): the pool has one thread per core and
/// never grows, so a few threads stuck on a slow disk stall every unrelated request. Flags the known ways it slips in:
/// - `Task.detached { … }.value` (or a `let` holding one, its `.value` read later in the file): offloading that still
///   runs on the pool. Use Core's `BlockingIO.run`.
/// - An `actor` calling a synchronous file API (`.write(to:`, `Data(contentsOf:`, `FileManager` mutations, …) in its
///   body or any `extension` of it (any file) without its own executor (`unownedExecutor`, a serial queue:
///   `StateStore`). Calls inside a `BlockingIO.run`/`BlockingIO.runToCompletion`/`Deadline.run` trailing closure are fine.
/// - A `@concurrent` function calling one (#762): it runs on the pool too. Pure CPU work may stay `@concurrent`.
/// Calls through a helper type (`ScrollbackStore.write(_:…)`, `AttachmentFile.digest`) are not seen.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct BlockingIOGuardTests {
    typealias Token = SuiteTimeLimitGuardTests.Token

    /// The daemon (test harnesses and tools out of scope).
    static let sourceDirectories = ["packages/PercolatorCore/Sources/PercolatorCore", "packages/PercolatorCore/Sources/percolatord"]

    /// Calls taking a synchronous file-system round trip: `name` then `(`, optionally a first label.
    static let blockingCalls: [(name: Substring, label: Substring?)] = [
        ("write", "to"), ("Data", "contentsOf"), ("String", "contentsOf"), ("contentsOfDirectory", nil), ("moveItem", nil),
        ("removeItem", nil), ("createDirectory", nil), ("copyItem", nil), ("attributesOfItem", nil), ("replaceItemAt", nil),
        ("FileHandle", "forWritingTo"), ("FileHandle", "forReadingFrom"), ("FileHandle", "forUpdating"),
        ("FileHandle", "forReadingAtPath"), ("FileHandle", "forWritingAtPath"), ("FileHandle", "forUpdatingAtPath"),
    ]
    /// Trailing closures passed to `<name>.<method>` run on the I/O queue.
    static let offloaders: Set<Substring> = ["BlockingIO", "Deadline"]
    static let offloadingMethods: Set<Substring> = ["run", "runToCompletion"]

    enum Finding: Equatable {
        case detachedValue(line: Int)
        case blockingActor(name: String, line: Int)
        case blockingConcurrent(name: String, line: Int)
    }

    /// The body of an `actor X` or `extension X` declaration.
    struct Body {
        let name: String
        let line: Int
        let open: Int
        let end: Int
    }

    static func scan(_ source: String) -> [Token] {
        SuiteTimeLimitGuardTests.tokens(of: LayeringGuardTests.blankingCommentsAndStrings(in: source))
    }

    /// Findings of one file; `actors` = every actor's name -> whether it has its own executor (default: this file's).
    static func findings(in source: String, actors: [String: Bool]? = nil) -> [Finding] {
        let tokens = scan(source)
        return detachedValues(tokens) + blockingActors(tokens, actors: actors ?? Self.actors(in: [tokens])) + blockingConcurrents(tokens)
    }

    /// Index of the token closing the bracket opened at `open` (or the last index).
    static func closing(_ tokens: [Token], from open: Int) -> Int {
        let pairs: [Substring: Substring] = ["{": "}", "(": ")", "[": "]"]
        guard let close = pairs[tokens[open].text] else { return open }
        var depth = 0
        for index in open..<tokens.count {
            if tokens[index].text == tokens[open].text { depth += 1 }
            if tokens[index].text == close { depth -= 1 }
            if depth == 0 { return index }
        }
        return tokens.count - 1
    }

    static func text(_ tokens: [Token], _ index: Int) -> Substring? {
        tokens.indices.contains(index) ? tokens[index].text : nil
    }

    // MARK: Task.detached … .value

    static func detachedValues(_ tokens: [Token]) -> [Finding] {
        var found: [Finding] = []
        var held: [Substring: Int] = [:]
        for index in tokens.indices where tokens[index].text == "Task" && text(tokens, index + 1) == "." && text(tokens, index + 2) == "detached" {
            var body = index + 3
            if text(tokens, body) == "(" { body = closing(tokens, from: body) + 1 }
            guard text(tokens, body) == "{" else { continue }
            let end = closing(tokens, from: body)
            if text(tokens, end + 1) == ".", text(tokens, end + 2) == "value" || text(tokens, end + 2) == "result" {
                found.append(.detachedValue(line: tokens[index].line))
            } else if index >= 3, ["let", "var"].contains(tokens[index - 3].text), tokens[index - 1].text == "=" {
                held[tokens[index - 2].text] = tokens[index].line
            }
        }
        for index in tokens.indices.dropFirst(2) where text(tokens, index - 1) == "." {
            guard ["value", "result"].contains(tokens[index].text), let line = held[tokens[index - 2].text] else { continue }
            found.append(.detachedValue(line: line))
            held[tokens[index - 2].text] = nil
        }
        return found
    }

    // MARK: Actors doing blocking file work

    /// Bodies of `actor X {` and `extension X {` (a qualified or generic extension name is skipped).
    static func bodies(_ tokens: [Token], keyword: Substring) -> [Body] {
        tokens.indices.compactMap { index in
            guard tokens[index].text == keyword, text(tokens, index - 1) != ".", let name = text(tokens, index + 1),
                  name.first?.isLetter == true, text(tokens, index + 2) != ".",
                  let open = tokens[(index + 2)...].firstIndex(where: { $0.text == "{" }) else { return nil }
            return Body(name: String(name), line: tokens[index].line, open: open, end: closing(tokens, from: open))
        }
    }

    /// Every actor declared in `files` -> whether it or an extension of it declares `unownedExecutor`.
    static func actors(in files: [[Token]]) -> [String: Bool] {
        var actors: [String: Bool] = [:]
        for tokens in files {
            for body in bodies(tokens, keyword: "actor") { actors[body.name] = false }
        }
        for tokens in files {
            for body in bodies(tokens, keyword: "actor") + bodies(tokens, keyword: "extension") where actors[body.name] != nil {
                if tokens[body.open..<body.end].contains(where: { $0.text == "unownedExecutor" }) { actors[body.name] = true }
            }
        }
        return actors
    }

    static func blockingActors(_ tokens: [Token], actors: [String: Bool]) -> [Finding] {
        (bodies(tokens, keyword: "actor") + bodies(tokens, keyword: "extension"))
            .filter { actors[$0.name] == false && blocks(tokens, body: $0) }
            .map { .blockingActor(name: $0.name, line: $0.line) }
    }

    /// Whether `body` calls a blocking file API outside an offloading trailing closure.
    static func blocks(_ tokens: [Token], body: Body) -> Bool {
        var cursor = body.open + 1
        while cursor < body.end {
            let token = tokens[cursor].text
            if offloaders.contains(token), text(tokens, cursor + 1) == ".", let method = text(tokens, cursor + 2),
               offloadingMethods.contains(method) {
                var closure = cursor + 3
                if text(tokens, closure) == "(" { closure = closing(tokens, from: closure) + 1 }
                if text(tokens, closure) == "{" {
                    cursor = closing(tokens, from: closure) + 1
                    continue
                }
            }
            if text(tokens, cursor + 1) == "(", blockingCalls.contains(where: { call in
                call.name == token && (call.label == nil || (text(tokens, cursor + 2) == call.label && text(tokens, cursor + 3) == ":"))
            }) {
                return true
            }
            cursor += 1
        }
        return false
    }

    // MARK: @concurrent functions doing blocking file work

    /// Words that may stand between `@concurrent` and `func`.
    static let modifiers: Set<Substring> = [
        "private", "fileprivate", "internal", "package", "public", "open", "static", "class", "final", "override", "nonisolated",
        "mutating", "nonmutating",
    ]
    /// Tokens that end a signature without a body (a requirement) or start the next declaration.
    static let signatureEnds: Set<Substring> = [
        ";", "}", "func", "var", "let", "init", "subscript", "struct", "class", "enum", "actor", "extension", "protocol", "case",
    ]

    /// Bodies of `@concurrent <modifiers/attributes> func name<…>(…) … {`; nil for a bodiless requirement or `@concurrent`
    /// on a closure type.
    static func concurrentFunctions(_ tokens: [Token]) -> [Body] {
        tokens.indices.compactMap { index in
            guard tokens[index].text == "@concurrent" else { return nil }
            var function = index + 1
            while let word = text(tokens, function), word != "func" {
                guard modifiers.contains(word) || word.hasPrefix("@") else { return nil }
                function += 1
            }
            guard let name = text(tokens, function + 1),
                  let parameters = tokens[(function + 2)...].firstIndex(where: { $0.text == "(" }) else { return nil }
            var cursor = closing(tokens, from: parameters) + 1
            while let token = text(tokens, cursor), token != "{" {
                if signatureEnds.contains(token) { return nil }
                cursor += 1
            }
            guard cursor < tokens.count else { return nil }
            return Body(name: String(name), line: tokens[index].line, open: cursor, end: closing(tokens, from: cursor))
        }
    }

    static func blockingConcurrents(_ tokens: [Token]) -> [Finding] {
        concurrentFunctions(tokens).filter { blocks(tokens, body: $0) }.map { .blockingConcurrent(name: $0.name, line: $0.line) }
    }

    // MARK: - The repo

    @Test func noBlockingFileWorkOnTheCooperativePool() throws {
        var files: [(relative: String, tokens: [Token])] = []
        for directory in Self.sourceDirectories {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root).sorted(by: { $0.path < $1.path }) {
                let relative = String(file.path.dropFirst(LayeringGuardTests.repo.path.count).trimmingPrefix("/"))
                files.append((relative, Self.scan(try String(contentsOf: file, encoding: .utf8))))
            }
        }
        let actors = Self.actors(in: files.map(\.tokens))
        var problems: [String] = []
        for file in files {
            for finding in Self.detachedValues(file.tokens) + Self.blockingActors(file.tokens, actors: actors)
                + Self.blockingConcurrents(file.tokens) {
                switch finding {
                case let .detachedValue(line):
                    problems.append("\(file.relative):\(line): Task.detached awaited for its value runs on the pool: BlockingIO.run")
                case let .blockingActor(name, line):
                    problems.append("\(file.relative):\(line): actor \(name) does blocking file work on the pool")
                case let .blockingConcurrent(name, line):
                    problems.append("\(file.relative):\(line): @concurrent \(name) does blocking file work on the pool")
                }
            }
        }
        #expect(files.count > 300, "scanned only \(files.count) source files: wrong repo root?")
        #expect(actors["StateStore"] == true && actors["HostCacheStore"] == true, "the guard no longer sees the stores' executors")
        #expect(problems.isEmpty, """
            Blocking file work on a cooperative-pool thread stalls unrelated requests (#649): run it through \
            `BlockingIO.run`, or give the actor its own serial-queue executor (`StateStore`); `@concurrent` is the pool too:
            \(problems.joined(separator: "\n"))
            """)
    }

    // MARK: - The scanner

    @Test(arguments: [
        "let x = try await Task.detached(priority: .userInitiated) { try work() }.value",
        "_ = await Task.detached { 1 }.result",
        "let writes = Task.detached { () -> Int in 1 }\nlet done = await writes.value",
    ])
    func aDetachedValueIsFlagged(source: String) {
        #expect(Self.findings(in: source).contains { if case .detachedValue = $0 { true } else { false } }, Comment(rawValue: source))
    }

    @Test(arguments: [
        "let task = Task.detached { await sweep() }\nattachmentSweeper = task",
        "Task.detached { for await _ in output {} }",
        "let x = try await BlockingIO.run { try work() }",
        "let task = Task { 1 }\n_ = await task.value",
    ])
    func otherTasksPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func anActorWritingOnThePoolIsFlagged() {
        let source = """
            actor Cache {
                func save() throws {
                    try data.write(to: url, options: .atomic)
                }
            }
            """
        #expect(Self.findings(in: source) == [.blockingActor(name: "Cache", line: 1)])
    }

    /// An extension in another file counts, both for the blocking call and for the executor.
    @Test func extensionsInOtherFilesCount() {
        let declaration = Self.scan("actor Manager { var count = 0 }")
        let extensionFile = """
            import Foundation

            extension Manager {
                func clean() throws { try FileManager.default.removeItem(at: url) }
            }
            """
        let actors = Self.actors(in: [declaration, Self.scan(extensionFile)])
        #expect(Self.findings(in: extensionFile, actors: actors) == [.blockingActor(name: "Manager", line: 3)])

        let executor = Self.scan("""
            extension Manager {
                nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
            }
            """)
        let served = Self.actors(in: [declaration, Self.scan(extensionFile), executor])
        #expect(Self.findings(in: extensionFile, actors: served).isEmpty)
    }

    /// `BlockingIO.run(work)` has no trailing closure: the next block is not skipped as offloaded.
    @Test func aRunWithoutATrailingClosureSkipsNothing() {
        let source = """
            actor Cache {
                func load() async throws -> Data { try await BlockingIO.run(work) }
                func save() throws { try data.write(to: url) }
            }
            """
        #expect(Self.findings(in: source) == [.blockingActor(name: "Cache", line: 1)])
    }

    @Test(arguments: [
        // Its own executor.
        """
        actor Store {
            private let queue = DispatchSerialQueue(label: "x")
            nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
            func save() throws { try FileManager.default.removeItem(at: url) }
        }
        """,
        // Offloaded.
        """
        actor Cache {
            func load() async throws -> Data { try await BlockingIO.run { try Data(contentsOf: url) } }
            func drop() async { await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: url) } }
            func list() async throws -> [String] {
                try await Deadline.run(seconds: 5, timeoutMessage: "slow") { try FileManager.default.contentsOfDirectory(atPath: p) }
            }
        }
        """,
        // Not a file write.
        "actor Writer { func send() { handle.write(data) } }",
        // A class, not an actor (nor an extension of one).
        "final class Store { func save() throws { try data.write(to: url) } }\nextension Store { func f() { try? data.write(to: url) } }",
        // `actor` as a word.
        "let actor = store.actor\n@MainActor func f() { try? data.write(to: url) }",
    ])
    func otherCodePasses(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    /// `@concurrent` runs on the pool (#762): its sync file calls are flagged, wherever it is declared.
    @Test(arguments: [
        "@concurrent static func load(_ url: URL) async throws -> Data {\n    try Data(contentsOf: url)\n}",
        "struct S {\n    @concurrent private static func list(_ path: String) async -> [String] {\n        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []\n    }\n}",
        "final class C {\n    @concurrent\n    func open(_ file: URL) async throws {\n        let handle = try FileHandle(forWritingTo: file)\n        try handle.close()\n    }\n}",
        // A closure default argument is not the body.
        "@concurrent func f(_ x: () -> Void = {}) async { _ = try? Data(contentsOf: u) }",
        "@concurrent public nonisolated static func g<T>(_ t: T) async throws -> Data where T: Sendable { try Data(contentsOf: u) }",
        "@concurrent static func h() async { _ = FileHandle(forReadingAtPath: p) }",
    ])
    func aConcurrentFunctionDoingFileWorkIsFlagged(source: String) {
        #expect(Self.findings(in: source).contains { if case .blockingConcurrent = $0 { true } else { false } }, Comment(rawValue: source))
    }

    @Test(arguments: [
        // Pure CPU work.
        "@concurrent static func hash(_ data: Data) async -> Int { data.reduce(0) { $0 &+ Int($1) } }",
        // Offloaded.
        "@concurrent static func load(_ url: URL) async throws -> Data { try await BlockingIO.run { try Data(contentsOf: url) } }",
        // The next function's file work is not the @concurrent one's.
        "@concurrent static func f() async -> Int { 1 }\nfunc g() throws { try data.write(to: url) }",
        // A bodiless requirement never takes the next declaration's body.
        "protocol P { @concurrent func f() async }\nstruct S { func g() throws { try data.write(to: url) } }",
        // `@concurrent` on a closure type, not a function.
        "let work: @concurrent () async -> Void = {}\nfunc g() throws { try data.write(to: url) }",
    ])
    func otherConcurrentFunctionsPass(source: String) {
        #expect(Self.findings(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func aConcurrentFindingNamesTheFunctionAndItsLine() {
        let source = "enum E {\n    @concurrent static func load(_ url: URL) async throws -> Data { try Data(contentsOf: url) }\n}"
        #expect(Self.findings(in: source) == [.blockingConcurrent(name: "load", line: 2)])
    }
}
