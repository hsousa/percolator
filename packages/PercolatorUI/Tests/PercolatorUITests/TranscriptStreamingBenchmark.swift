import AppKit
import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Main-thread time per streamed publish (#628): rows built and applied to the table, at 200 and 2,000 rows, the full
/// way (`TranscriptBuilder.rows` + a full diff, as before #628) and the incremental way (`IncrementalTranscript` + the
/// change hint), the latter also with the live activity row (#579). Opt-in, timing only: `PERCOLATOR_BENCHMARK=1 scripts/test.sh PercolatorUI --filter TranscriptStreamingBenchmark`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_BENCHMARK"] == "1"), .timeLimit(.minutes(5)))
struct TranscriptStreamingBenchmark {
    typealias Fixtures = IncrementalTranscriptTests

    static func conversation(exchanges: Int) -> Fixtures.Driver {
        var driver = Fixtures.Driver()
        let reply = String(repeating: "A longer explanation sentence with `code` and **bold**. ", count: 30)
        for exchange in 0 ..< exchanges {
            driver.apply(Fixtures.user("u\(exchange)"))
            driver.apply(Fixtures.start("m\(exchange)"))
            driver.apply(Fixtures.final("m\(exchange)", [
                .text(reply), Fixtures.tool("t\(exchange)"), Fixtures.tool("r\(exchange)"), Fixtures.tool("e\(exchange)"), .text(reply),
            ]))
            for id in ["t", "r", "e"] {
                driver.apply(.toolResult(ToolResult(toolUseID: "\(id)\(exchange)", content: String(repeating: "output line\n", count: 200), isError: false, truncated: false)))
            }
            driver.apply(Fixtures.turn())
        }
        driver.apply(Fixtures.user("now"))
        driver.apply(Fixtures.start("live"))
        driver.apply(Fixtures.block("live", 0, .text("")))
        driver.activity = AgentActivity(isTurnActive: true)
        driver.publish()
        return driver
    }

    /// Mean ms per publish over `chunks` streamed chunks.
    static func perPublish(exchanges: Int, incremental: Bool, showingActivity: Bool = false, chunks: Int = 60) -> (ms: Double, rows: Int) {
        var driver = conversation(exchanges: exchanges)
        let transcript = IncrementalTranscript(showingActivity: showingActivity)
        let coordinator = TranscriptTableCoordinator()
        coordinator.makeScrollView().frame = NSRect(x: 0, y: 0, width: 760, height: 700)
        defer { coordinator.dismantle() }
        func publish() -> TranscriptRows {
            incremental ? driver.build(transcript) : TranscriptRows(driver.reference())
        }
        coordinator.update(TranscriptTableIncrementalTests.input(publish()))
        var total = 0.0
        var count = 0
        for chunk in 0 ..< chunks {
            driver.apply(Fixtures.delta("live", 0, "word\(chunk) "))
            driver.publish()
            let start = ContinuousClock.now
            let rows = publish()
            coordinator.update(TranscriptTableIncrementalTests.input(rows))
            total += (ContinuousClock.now - start) / .milliseconds(1)
            count = rows.count
        }
        return (total / Double(chunks), count)
    }

    @Test func report() {
        for exchanges in [33, 333] {
            let full = Self.perPublish(exchanges: exchanges, incremental: false)
            let incremental = Self.perPublish(exchanges: exchanges, incremental: true)
            let activity = Self.perPublish(exchanges: exchanges, incremental: true, showingActivity: true)
            print(String(
                format: "TranscriptStreamingBenchmark rows=%d full=%.3fms incremental=%.3fms withActivity=%.3fms",
                full.rows, full.ms, incremental.ms, activity.ms
            ))
        }
    }
}
