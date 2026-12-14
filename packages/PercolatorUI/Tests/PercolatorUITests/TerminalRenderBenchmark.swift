#if os(macOS)
import AppKit
import Darwin
import Foundation
import SwiftTerm
import Synchronization
import Testing
@testable import PercolatorUI

/// SwiftTerm's two renderers (CoreGraphics, Metal) on the same `SwiftTermRenderer` (off-main feed queue, as in the app),
/// same font and pane size, over the workloads where drawing cost shows (#572): an output flood, full-screen TUI redraws,
/// a scrolling editor, dense truecolor, CJK/emoji/Nerd Font text, and keystroke echo latency. Reports throughput, frames,
/// frame-stage times (SwiftTerm's in-process stats), process and main-thread CPU, task energy. Not measured: GPU time
/// (the task's GPU counter reads 0 on Apple silicon) and glyph-atlas memory (process footprint is noise between runs).
/// The baseline for SwiftTerm bumps and any renderer of ours (#25).
///
/// Opt-in, on the main screen but hidden (`showOnScreenHidden`: Metal presents only on a screen), timing only, in an
/// optimized Debug build in its own scratch folder (-Onone taxes Metal's Swift-side work far more than CoreText's;
/// `-c release` compiles out other tests' DEBUG seams): `PERCOLATOR_BENCHMARK=1 SWIFTTERM_PROFILE_STATS=1
/// [PERCOLATOR_BENCHMARK_OUT=<file.md>] scripts/test.sh PercolatorUI -Xswiftc -O --scratch-path
/// packages/PercolatorUI/.build/bench-opt --filter TerminalRenderBenchmark`. `PERCOLATOR_BENCHMARK_QUICK=1`: one second
/// per run, 200x60 only.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(30)))
struct TerminalRenderBenchmark {
    static let quick = ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_QUICK"] == "1"
    static let seconds: Double = quick ? 1 : 5

    enum Renderer: String, CaseIterable { case coreGraphics = "cg", metal }

    // MARK: Workloads

    /// Deterministic byte streams shaped like the real programs (escape sequences, colours, scroll regions); a fixed-seed
    /// generator so every run and both renderers see the same bytes.
    struct Workload {
        let name: String
        /// Paced: one update per 60 Hz tick (equal work, so CPU/energy compare); unpaced: as fast as the queue takes it.
        let paced: Bool
        let update: (_ cols: Int, _ rows: Int, _ step: Int, _ random: inout Random) -> [UInt8]
    }

    struct Random {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        mutating func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }
    }

    nonisolated static func esc(_ text: String) -> [UInt8] { Array("\u{1B}[\(text)".utf8) }
    nonisolated static func sgr(_ codes: String) -> [UInt8] { esc("\(codes)m") }

    static let words = ["Compiling", "PercolatorCore", "SessionStore.swift", "warning:", "unused", "variable", "let", "value",
                        "Linking", "percolatord", "Build", "complete!", "error:", "cannot", "find", "type", "in", "scope"]
    static let cjk = ["終端", "レンダラー", "测试", "한국어", "文字化け", "日本語の入力", "表示", "速度"]
    static let emoji = ["🚀", "✅", "❌", "🔥", "📦", "🧪", "👍🏽", "🇵🇹", "👨‍👩‍👧"]
    /// Powerline separators and Nerd Font icons (Private Use Area: the bundled fallback font draws them).
    static let nerd = ["\u{E0B0}", "\u{E0B2}", "\u{F121}", "\u{F07B}", "\u{E718}", "\u{F418}", "\u{E0A0}"]

    /// A build log: coloured diagnostics, varying lengths, scrolling (`swift build`, `cat` of a log).
    static let flood = Workload(name: "flood", paced: false) { cols, _, _, random in
        var out: [UInt8] = []
        for _ in 0 ..< 64 {
            var line = ""
            let length = 3 + random.below(14)
            for index in 0 ..< length {
                let word = words[random.below(words.count)]
                switch word {
                case "warning:": line += "\u{1B}[1;33m\(word)\u{1B}[0m"
                case "error:": line += "\u{1B}[1;31m\(word)\u{1B}[0m"
                default: line += index == 0 ? "\u{1B}[32m\(word)\u{1B}[0m" : word
                }
                line += " "
            }
            out += Array(line.prefix(cols * 2).utf8) + [13, 10]
        }
        return out
    }

    /// htop-like: home, then every row repainted (256-colour meters, numbers changing), each update a full screen.
    static let tui = Workload(name: "tui-redraw", paced: true) { cols, rows, step, random in
        var out = esc("H")
        for row in 0 ..< rows {
            out += esc("\(row + 1);1H")
            if row < 8 {
                let filled = random.below(max(1, cols - 12))
                out += sgr("1;36") + Array(String(format: "%3d", row).utf8) + sgr("0") + Array("[".utf8)
                out += sgr("38;5;\(40 + row)") + Array(String(repeating: "|", count: filled).utf8)
                out += sgr("0") + Array(String(repeating: " ", count: max(0, cols - 12 - filled)).utf8) + Array("]".utf8)
            } else {
                let selected = row == 10 + step % max(1, rows - 12)
                out += sgr(selected ? "30;46" : "0")
                let fields = String(format: "%6d user  20 0 %7dM %6dM S %5.1f %4.1f  %@",
                                    1000 + row, random.below(9000), random.below(900), Double(random.below(1000)) / 10,
                                    Double(random.below(100)) / 10, words[row % words.count])
                out += Array(fields.padding(toLength: cols, withPad: " ", startingAt: 0).prefix(cols).utf8)
                out += sgr("0")
            }
        }
        return out
    }

    /// vim scrolling: scroll region above the status line, one line scrolled in per update with syntax colours, status line
    /// and cursor updated.
    static let editor = Workload(name: "vim-scroll", paced: true) { cols, rows, step, random in
        var out = esc("1;\(rows - 1)r") + esc("\(rows - 1);1H") + esc("S")
        out += sgr("38;5;243") + Array(String(format: "%5d ", step).utf8)
        var line = ""
        for _ in 0 ..< 6 + random.below(8) {
            let colour = [33, 34, 35, 36, 32][random.below(5)]
            line += "\u{1B}[\(colour)m\(words[random.below(words.count)])\u{1B}[0m "
        }
        out += Array(line.utf8)
        out += esc("r") + esc("\(rows);1H") + sgr("7")
        out += Array("NORMAL  Sources/File.swift  line \(step)".padding(toLength: cols, withPad: " ", startingAt: 0).prefix(cols).utf8)
        out += sgr("0") + esc("\(rows / 2);8H")
        return out
    }

    /// Every cell its own truecolor foreground and background, whole screen repainted (vtebench dense_cells shape).
    static let truecolor = Workload(name: "truecolor", paced: true) { cols, rows, _, random in
        var out = esc("H")
        for row in 0 ..< rows {
            out += esc("\(row + 1);1H")
            for _ in 0 ..< cols {
                out += sgr("38;2;\(random.below(256));\(random.below(256));\(random.below(256));48;2;\(random.below(256));\(random.below(256));\(random.below(256))")
                out.append(UInt8(0x21 + random.below(94)))
            }
        }
        return out + sgr("0")
    }

    /// CJK (wide cells), emoji (colour glyphs, ZWJ, skin tones, flags), Nerd Font icons, combining marks, scrolling: the
    /// glyph atlas and font fallback work.
    static let glyphs = Workload(name: "cjk-emoji-nerd", paced: true) { cols, _, step, random in
        var out: [UInt8] = []
        for _ in 0 ..< 4 {
            var line = "\u{1B}[1;34m" + nerd[random.below(nerd.count)] + "\u{1B}[0m "
            var width = 2
            while width < cols - 6 {
                switch random.below(5) {
                case 0: line += cjk[random.below(cjk.count)]; width += 6
                case 1: line += emoji[random.below(emoji.count)]; width += 2
                case 2: line += nerd[random.below(nerd.count)]; width += 1
                case 3: line += "e\u{301}a\u{308}n\u{303}"; width += 3
                default: line += "step\(step)"; width += 6
                }
                line += " "; width += 1
            }
            out += Array(line.utf8) + [13, 10]
        }
        return out
    }

    static let workloads = [flood, tui, editor, truecolor, glyphs]

    // MARK: Measures

    struct Usage {
        var cpu: Double = 0, mainCPU: Double = 0, energy: UInt64 = 0

        static func now(main: thread_act_t) -> Usage {
            var usage = Usage()
            var rusage = rusage()
            getrusage(RUSAGE_SELF, &rusage)
            usage.cpu = seconds(rusage.ru_utime) + seconds(rusage.ru_stime)
            var thread = thread_basic_info()
            var threadCount = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &thread) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(threadCount)) {
                    thread_info(main, thread_flavor_t(THREAD_BASIC_INFO), $0, &threadCount)
                }
            }
            usage.mainCPU = Double(thread.user_time.seconds + thread.system_time.seconds)
                + Double(thread.user_time.microseconds + thread.system_time.microseconds) / 1e6
            var power = task_power_info_v2()
            var powerCount = mach_msg_type_number_t(MemoryLayout<task_power_info_v2>.size / MemoryLayout<natural_t>.size)
            _ = withUnsafeMutablePointer(to: &power) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(powerCount)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &powerCount)
                }
            }
            usage.energy = power.task_energy
            return usage
        }

        static func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
    }

    /// Presentation times from SwiftTerm's `onFramePresented` (main thread for CoreGraphics, the render loop for Metal).
    final class Presentations: Sendable {
        let times = Mutex<[ContinuousClock.Instant]>([])
        var count: Int { times.withLock { $0.count } }
        func record() { times.withLock { $0.append(.now) } }
        func first(after instant: ContinuousClock.Instant) -> ContinuousClock.Instant? {
            times.withLock { $0.first { $0 > instant } }
        }
        func reset() { times.withLock { $0.removeAll() } }
    }

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }

    static func ms(_ duration: Duration) -> Double { duration / .milliseconds(1) }
    static func fmt(_ value: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", value) }

    // MARK: Harness

    struct Pane {
        let window: TestWindow
        let renderer: SwiftTermRenderer
        let cols: Int
        let rows: Int
    }

    /// An on-screen window holding the renderer at `cols`x`rows` (nil = the whole main screen).
    func makePane(_ renderer: Renderer, cols: Int?, rows: Int?) throws -> Pane {
        let screen = try #require(NSScreen.main).visibleFrame
        let view = SwiftTermRenderer(frame: CGRect(origin: .zero, size: screen.size))
        // The benchmark picks the renderer, not the app's default (Metal once in a window, #1390).
        view.enableMetal = { _ in }
        if let cols, let rows { view.resize(cols: cols, rows: rows) }
        let size = cols == nil ? screen.size : view.getOptimalFrameSize().size
        let window = TestWindow(size: size, styleMask: [.borderless])
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView = view
        window.showOnScreenHidden()
        // A test process's window may never report itself visible: measure regardless (SwiftTerm's benchmark switch).
        view.suspendsRenderingWhenNotVisible = false
        if renderer == .metal { try view.setUseMetal(true) }
        let dimensions = view.terminalDimensions
        return Pane(window: window, renderer: view, cols: dimensions.cols, rows: dimensions.rows)
    }

    func run(_ workload: Workload, on renderer: Renderer, cols: Int?, rows: Int?, presentations: Presentations) async throws -> String {
        let main = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, main) }
        let pane = try makePane(renderer, cols: cols, rows: rows)
        defer { pane.window.close() }
        if renderer == .metal { #expect(pane.renderer.isUsingMetalRenderer) }
        var random = Random()
        // Steady block cursor: no blink frames.
        pane.renderer.feed(Data(Self.esc("2 q")))
        // Warm-up: fonts, atlas, caches. Fixed rounds, never a deadline (`WallClockWaitGuardTests`).
        var step = 0
        for _ in 0 ..< 30 {
            pane.renderer.feed(Data(workload.update(pane.cols, pane.rows, step, &random)))
            step += 1
            await pane.renderer.waitForRoom()
            await runMainLoop(for: 1.0 / 60)
        }
        await pane.renderer.drained()
        await runMainLoop(for: 0.2)

        TerminalProfiling.reset()
        pane.renderer.resetDiagnostics()
        presentations.reset()
        let before = Usage.now(main: main)
        let start = ContinuousClock.now
        var bytes = 0
        var tick = start
        // Fixed work: paced = `seconds` of 60 Hz updates (equal work, so CPU/energy compare); unpaced = a fixed number of
        // updates as fast as the queue takes them (throughput = bytes over the time they took).
        let rounds = workload.paced ? Int(Self.seconds * 60) : Int(Self.seconds * 4_000)
        for _ in 0 ..< rounds {
            let update = workload.update(pane.cols, pane.rows, step, &random)
            bytes += update.count
            step += 1
            pane.renderer.feed(Data(update))
            if workload.paced {
                tick += .microseconds(16_667)
                // Returns at once when the test is cancelled: the remaining rounds then run without waiting.
                let wait = tick - ContinuousClock.now
                if wait > .zero { await runMainLoop(for: wait / .seconds(1)) }
            } else {
                await pane.renderer.waitForRoom()
                await Task.yield()
            }
        }
        await pane.renderer.drained()
        let elapsed = ContinuousClock.now - start
        await runMainLoop(for: 0.1)
        let after = Usage.now(main: main)
        let seconds = elapsed / .seconds(1)

        let times = presentations.times.withLock { $0 }
        let intervals = zip(times.dropFirst(), times).map { Self.ms($0 - $1) }
        let stats = TerminalProfiling.summaries()
        func stage(_ name: String) -> String {
            let matching = stats.filter { $0.event == name && ($0.owner == nil || $0.owner == "main") }
            guard let summary = matching.max(by: { $0.count < $1.count }), summary.count > 0 else { return "-" }
            return "\(Self.fmt(summary.p50Ms, 2))/\(Self.fmt(summary.p99Ms, 2))"
        }
        let diagnostics = pane.renderer.diagnostics
        let columns: [String] = [
            workload.name, renderer.rawValue, "\(pane.cols)x\(pane.rows)",
            Self.fmt(Double(bytes) / 1e6 / seconds, 2),
            Self.fmt(Double(times.count) / seconds),
            Self.fmt(Self.percentile(intervals, 0.5)), Self.fmt(Self.percentile(intervals, 0.95)),
            stage("Frame.Draw"), stage("Frame.Refresh"), stage("Metal.BuildDrawData"), stage("Metal.Encode"),
            Self.fmt((after.cpu - before.cpu) / seconds * 100),
            Self.fmt((after.mainCPU - before.mainCPU) / seconds * 100),
            Self.fmt(Double(after.energy &- before.energy) / 1e9 / seconds, 3),
            "\(diagnostics.ticks)/\(diagnostics.frames)/\(diagnostics.renders)"
                + (pane.window.occlusionState.contains(.visible) ? "" : " occluded"),
        ]
        return "| " + columns.joined(separator: " | ") + " |"
    }

    static let header = """
        | workload | renderer | pane | MB/s | fps | frame gap p50 ms | p95 | draw p50/p99 ms | refresh | metal build | metal encode \
        | CPU % | main % | energy W | ticks/frames/renders |
        |---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
        """

    /// Keystroke echo: one character fed (as the PTY's echo arrives) at typing pace, time to the next presented frame.
    func latency(on renderer: Renderer, presentations: Presentations) async throws -> String {
        let pane = try makePane(renderer, cols: 200, rows: 60)
        defer { pane.window.close() }
        pane.renderer.feed(Data(Self.esc("2 q") + Array("$ ".utf8)))
        await pane.renderer.drained()
        await runMainLoop(for: 0.5)
        var samples: [Double] = []
        let keys = Array("the quick brown fox jumps over the lazy dog ".utf8)
        for index in 0 ..< (Self.quick ? 40 : 200) {
            presentations.reset()
            let sent = ContinuousClock.now
            pane.renderer.feed(Data([keys[index % keys.count]]))
            // The presentation's own timestamp is the sample, so the poll's interval doesn't blur it.
            _ = await waitFor(every: .milliseconds(1)) { presentations.first(after: sent) != nil }
            if let presented = presentations.first(after: sent) { samples.append(Self.ms(presented - sent)) }
            await runMainLoop(for: 0.06)
        }
        return "| keystroke echo | \(renderer.rawValue) | \(Self.fmt(Self.percentile(samples, 0.5), 2)) | "
            + "\(Self.fmt(Self.percentile(samples, 0.95), 2)) | \(Self.fmt(samples.max() ?? .nan, 2)) | \(samples.count) |"
    }

    @Test func renderers() async throws {
        #expect(TerminalProfiling.isRecording, "run with SWIFTTERM_PROFILE_STATS=1 for the frame-stage columns")
        let presentations = Presentations()
        TerminalView.onFramePresented = { presentations.record() }
        defer { TerminalView.onFramePresented = nil }
        let screen = try #require(NSScreen.main)
        var report = ["TerminalRenderBenchmark: screen \(Int(screen.frame.width))x\(Int(screen.frame.height)) pt @\(screen.backingScaleFactor)x, "
                      + "\(Self.seconds) s per run", Self.header]
        let sizes: [(Int?, Int?)] = Self.quick ? [(200, 60)] : [(200, 60), (nil, nil)]
        for workload in Self.workloads {
            for (cols, rows) in sizes {
                for renderer in Renderer.allCases {
                    report.append(try await run(workload, on: renderer, cols: cols, rows: rows, presentations: presentations))
                }
            }
        }
        report.append("")
        report.append("| latency | renderer | p50 ms | p95 ms | max ms | samples |")
        report.append("|---|---|---|---|---|---|")
        for renderer in Renderer.allCases {
            report.append(try await latency(on: renderer, presentations: presentations))
        }
        let text = report.joined(separator: "\n")
        print(text)
        if let path = ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK_OUT"] {
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
#endif
