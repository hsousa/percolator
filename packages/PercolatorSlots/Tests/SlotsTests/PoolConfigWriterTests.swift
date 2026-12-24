import Foundation
@testable import Slots
import Testing

/// `PoolConfig.setBudget`: the machine-wide budget writer behind the daemon's `host.setSetting` (#307).
@Suite(.timeLimit(.minutes(1))) struct PoolConfigWriterTests {
    let root = TempRoot()
    var file: URL { root.url.appending(path: "config.json") }

    private func object() throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }

    @Test func missingFileIsCreated() throws {
        try PoolConfig.setBudget(pool: "xcode", budget: 4, configFile: file)
        #expect(PoolConfig.configuredBudget(pool: "xcode", configFile: file) == 4)
    }

    @Test func missingDirectoryIsCreated() throws {
        let nested = root.url.appending(path: "v1/config.json")
        try PoolConfig.setBudget(pool: "vm", budget: 2, configFile: nested)
        #expect(PoolConfig.configuredBudget(pool: "vm", configFile: nested) == 2)
    }

    @Test func keepsOtherPoolsAndKeys() throws {
        let original = #"{"pools":{"vm":{"budget":2,"note":"x"},"xcode":{"budget":3,"extra":true}},"other":{"a":1}}"#
        try Data(original.utf8).write(to: file)
        try PoolConfig.setBudget(pool: "xcode", budget: 6, configFile: file)
        let written = try object()
        let pools = try #require(written["pools"] as? [String: Any])
        #expect((pools["vm"] as? [String: Any])?["budget"] as? Int == 2)
        #expect((pools["vm"] as? [String: Any])?["note"] as? String == "x")
        #expect((pools["xcode"] as? [String: Any])?["budget"] as? Int == 6)
        #expect((pools["xcode"] as? [String: Any])?["extra"] as? Bool == true)
        #expect((written["other"] as? [String: Any])?["a"] as? Int == 1)
    }

    @Test func addsANewPool() throws {
        try Data(#"{"pools":{"xcode":{"budget":3}}}"#.utf8).write(to: file)
        try PoolConfig.setBudget(pool: "sim-1", budget: 1, configFile: file)
        #expect(PoolConfig.configuredBudget(pool: "xcode", configFile: file) == 3)
        #expect(PoolConfig.configuredBudget(pool: "sim-1", configFile: file) == 1)
    }

    @Test(arguments: ["", "Xcode", "a/b", "..", String(repeating: "a", count: 65)])
    func rejectsInvalidPoolNames(_ pool: String) throws {
        try Data(#"{"pools":{}}"#.utf8).write(to: file)
        #expect(throws: SlotError.invalidPool(pool)) { try PoolConfig.setBudget(pool: pool, budget: 2, configFile: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == #"{"pools":{}}"#)
    }

    @Test(arguments: [0, -1, 65, Int.max])
    func rejectsOutOfRangeBudgets(_ budget: Int) throws {
        #expect(throws: SlotError.self) { try PoolConfig.setBudget(pool: "xcode", budget: budget, configFile: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(arguments: ["not json", "[1,2]", #"{"pools":[1]}"#, #"{"pools":{"xcode":5}}"#, ""])
    func corruptFileThrowsAndIsUntouched(_ contents: String) throws {
        try Data(contents.utf8).write(to: file)
        #expect(throws: SlotError.self) { try PoolConfig.setBudget(pool: "xcode", budget: 2, configFile: file) }
        #expect(try String(contentsOf: file, encoding: .utf8) == contents)
    }

    /// macOS runs at most two macOS VMs (#1562).
    @Test func theVMBudgetStopsAtTwo() throws {
        #expect(throws: SlotError.self) { try PoolConfig.setBudget(pool: "vm", budget: 3, configFile: file) }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try PoolConfig.setBudget(pool: "vm", budget: 2, configFile: file)
        #expect(PoolConfig.configuredBudget(pool: "vm", configFile: file) == 2)
    }

    @Test func concurrentWritersKeepEveryPool() async throws {
        let file = file
        let pools = (0..<16).map { "pool-\($0)" }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, pool) in pools.enumerated() {
                group.addTask { try PoolConfig.setBudget(pool: pool, budget: index % 64 + 1, configFile: file) }
            }
            try await group.waitForAll()
        }
        for (index, pool) in pools.enumerated() {
            #expect(PoolConfig.configuredBudget(pool: pool, configFile: file) == index % 64 + 1)
        }
    }

    @Test func writtenBudgetDrivesTheStore() throws {
        try PoolConfig.setBudget(pool: "xcode", budget: 5, configFile: file)
        let store = SlotStore(root: root.url)
        #expect(store.configFile == file)
        #expect(store.budget(pool: "xcode", environment: [:]) == 5)
        try store.setBudget(pool: "xcode", budget: 7)
        #expect(store.budget(pool: "xcode", environment: [:]) == 7)
    }

    @Test func installedShimsAreDetected() throws {
        let directory = root.url.appending(path: "shims")
        #expect(!ShimInstaller.isInstalled(in: directory))
        _ = try ShimInstaller.install(into: directory, xcslot: "/usr/local/bin/xcslot")
        #expect(ShimInstaller.isInstalled(in: directory))
        // Installed before the xcrun shim existed: builds started outside Percolator still queue.
        try FileManager.default.removeItem(at: directory.appending(path: "xcrun"))
        #expect(ShimInstaller.isInstalled(in: directory))
        try Data("#!/bin/sh\necho foreign\n".utf8).write(to: directory.appending(path: "swift"))
        #expect(!ShimInstaller.isInstalled(in: directory))
    }
}
