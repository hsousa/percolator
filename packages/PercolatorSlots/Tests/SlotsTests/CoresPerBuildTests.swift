import Foundation
import Slots
import SlotsClient
import Testing

/// "Cores per build" (#1299): parsing, the cap and where the setting comes from.
@Suite(.timeLimit(.minutes(1)))
struct CoresPerBuildTests {
    @Test(arguments: [
        ("auto", SlotsCoresPerBuild.auto), ("all", .all), ("fair", .fair), ("1", .cores(1)), ("12", .cores(12)),
        (" 12 ", .cores(12)), ("1024", .cores(1024)),
    ])
    func parses(_ text: String, _ expected: SlotsCoresPerBuild) {
        #expect(SlotsCoresPerBuild(text: text) == expected)
    }

    @Test(arguments: ["", "0", "-1", "1025", "1.5", "ALL", "+3", "0x10", "99999999999999999999"])
    func refuses(_ text: String) {
        #expect(SlotsCoresPerBuild(text: text) == nil)
    }

    /// (setting, cores, weight, budget, cap).
    @Test(arguments: [
        (SlotsCoresPerBuild.auto, 18, 1, 3, 12), (.auto, 18, 2, 3, 18), (.auto, 8, 1, 2, 8), (.auto, 2, 1, 64, 1),
        (.fair, 18, 1, 3, 6), (.fair, 18, 2, 3, 12), (.fair, 18, 4, 3, 18), (.fair, 2, 1, 8, 1),
        (.cores(4), 18, 1, 3, 4), (.cores(4), 18, 3, 3, 12), (.cores(40), 18, 1, 3, 18), (.cores(1024), 18, Int.max, 3, 18),
        (.fair, 18, Int.max, 3, 18), (.auto, 18, 1, 0, 18), (.auto, 18, 0, 3, 12),
    ])
    func cap(_ setting: SlotsCoresPerBuild, _ cores: Int, _ weight: Int, _ budget: Int, _ expected: Int) {
        #expect(JobsHint.cap(setting, cores: cores, weight: weight, budget: budget) == expected)
    }

    @Test func theDocumentAndSnapshotFormsRoundTrip() throws {
        let reply = SlotsQueueReply<SlotsCoresSet>.decode(
            Data(try SlotsAPI.line(SlotsCoresSet(value: "fair")).utf8), kind: SlotsCoresSet.kind)
        #expect(reply == .value(SlotsCoresSet(value: "fair")))
        let pool = StoreSnapshot.Pool(name: "xcode", budget: 3, running: [], waiting: [], coresPerBuild: .cores(4))
        let data = try JSONEncoder().encode(pool)
        #expect(try JSONDecoder().decode(StoreSnapshot.Pool.self, from: data) == pool)
        let hostile = String(decoding: data, as: UTF8.self).replacingOccurrences(of: #""4""#, with: #""lots""#)
        #expect(try JSONDecoder().decode(StoreSnapshot.Pool.self, from: Data(hostile.utf8)).coresPerBuild == nil)
    }

    @Test func anOutOfRangeNumberIsNeverWritten() {
        let file = FileManager.default.temporaryDirectory.appending(path: "cores-\(UUID().uuidString)/config.json")
        #expect(throws: SlotError.self) { try PoolConfig.setCoresPerBuild(.cores(0), configFile: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func allHasNoCap() {
        #expect(JobsHint.cap(.all, cores: 18, weight: 1, budget: 3) == nil)
    }

    /// Three builds started one after another on 18 cores at budget 3 get 12, 9 and 6.
    @Test func theCapLimitsTheShare() {
        let cap = JobsHint.cap(.auto, cores: 18, weight: 1, budget: 3)
        #expect([0, 1, 2].map { JobsHint.jobs(cores: 18, weight: 1, used: $0, cap: cap) } == [12, 9, 6])
    }
}
