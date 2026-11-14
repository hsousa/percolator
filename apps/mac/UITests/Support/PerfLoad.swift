import Foundation
import PercolatorClient
import PercolatorProtocol
import XCTest

/// The under-load scenario of the perf runs (#626; `scripts/perf.sh --load` sets `PERCOLATOR_PERF_LOAD=1` in the runner):
/// one busy loop per core at default priority, plus a real build running in a terminal of a session the measurement
/// doesn't show: parallel `swiftc -c` over generated files, over and over, printing a line per file. The daemon reads that
/// output, and its git watcher sees the session's untracked build products churn (a `TestDaemon(gitStatus: true)`).
/// `@unchecked Sendable`: a test drives it from one task at a time; its teardown block captures it.
final class PerfLoad: @unchecked Sendable {
    static var isRequested: Bool { ProcessInfo.processInfo.environment["PERCOLATOR_PERF_LOAD"] == "1" }

    static let generatedFiles = 160
    static var jobs: Int { ProcessInfo.processInfo.activeProcessorCount }

    private var burners: [Process] = []

    /// Starts the build in a new terminal of `session` (the daemon runs `TestDaemon`'s scripted shell, so the shell IS the
    /// build) and the CPU burners. Waits until the build has compiled something, so a measurement starts under load.
    /// `session` must be a worktree session (the build's products stay out of the other sessions' workspaces).
    func start(daemon: TestDaemon, in session: Session) async throws {
        guard case let .worktree(path, _, _, _) = session.workspace else {
            throw HarnessError.timedOut("a worktree session to build in (got \(session.name))")
        }
        let workspace = URL(fileURLWithPath: path)
        try daemon.scriptTerminalShell(Self.buildScript(files: Self.generatedFiles, jobs: Self.jobs))
        try await daemon.withConnection { client, _ in
            let params = TerminalOpenParams(sessionID: session.id, preset: nil, cols: 120, rows: 40)
            guard case .terminal = try await client.request(.terminalOpen(params)) else { throw ClientError.unexpectedResponse }
        }
        let built = workspace.appending(path: ".perf-load/build")
        _ = try await daemon.poll("the load build's first object file", timeout: .seconds(120)) {
            let objects = (try? FileManager.default.contentsOfDirectory(atPath: built.path)) ?? []
            return objects.contains { $0.hasSuffix(".o") } ? true : nil
        }
        for _ in 0 ..< Self.jobs {
            // Spins while this runner lives: a runner that dies on a failed assertion skips teardown, and a plain `yes`
            // would then hold every core until someone kills it.
            let burner = Process()
            burner.executableURL = URL(fileURLWithPath: "/bin/zsh")
            burner.arguments = ["-fc", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2> /dev/null; do :; done"]
            try burner.run()
            burners.append(burner)
        }
    }

    /// Ends the burners; the build ends with the daemon (the harness kills it, and its terminals' process groups).
    func stop() {
        for burner in burners where burner.isRunning { burner.terminate() }
        burners = []
    }

    /// zsh body for the terminal: writes `files` generic-heavy Swift files under `.perf-load/src`, then compiles all of
    /// them `jobs` at a time into `.perf-load/build`, again and again.
    static func buildScript(files: Int, jobs: Int) -> String {
        """
        root=$PWD/.perf-load
        mkdir -p $root/src
        cat > $root/template.swift <<'SWIFT'
        struct ModelNUM<Element: Hashable & Comparable> {
            var items: [Element]
            func ranked() -> [(Element, Int)] { Dictionary(grouping: items, by: { $0 }).map { ($0.key, $0.value.count) }.sorted { $0.0 < $1.0 } }
            func pairs() -> [(Element, Element)] { zip(items, items.dropFirst()).filter { $0 < $1 }.map { ($0, $1) } }
        }
        func workNUM() -> Int {
            let model = ModelNUM(items: (0 ..< 4000).map { ($0 * 7919) % 1013 })
            let text = ModelNUM(items: (0 ..< 400).map { "item-\\($0 % 37)" })
            return model.ranked().count + model.pairs().count + text.ranked().count + text.pairs().count
        }
        SWIFT
        for (( i = 1; i <= \(files); i++ )); do sed "s/NUM/$i/g" $root/template.swift > $root/src/file$i.swift; done
        while true; do
          rm -rf $root/build
          mkdir -p $root/build
          print -l $root/src/*.swift | xargs -P \(jobs) -I{} /bin/zsh -fc 'xcrun swiftc -O -parse-as-library -c "$1" -o "$2/${1:t:r}.o" && print -r -- "compiled ${1:t}"' _ {} $root/build
        done
        """
    }
}
