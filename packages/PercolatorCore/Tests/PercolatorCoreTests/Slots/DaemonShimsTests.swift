import Foundation
@testable import PercolatorCore
import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct DaemonShimsTests {
    struct Rig {
        let temp: TempDir
        let dir: URL
        let binary: URL

        init() throws {
            temp = try TempDir()
            dir = temp.url.appending(path: "home/xcslot/shims")
            binary = temp.url.appending(path: "bin/xcslot")
            try Self.makeExecutable(binary)
        }

        static func makeExecutable(_ url: URL) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: url)
            #expect(chmod(url.path, 0o755) == 0)
        }

        func shim(_ tool: ShimTool) -> URL { dir.appending(path: tool.rawValue) }
        func contents(_ tool: ShimTool) -> String? { try? String(contentsOf: shim(tool), encoding: .utf8) }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    @Test func enabledWritesShimsAndPutsDirectoryFirst() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let shims = DaemonShims(directory: rig.dir, binary: rig.binary)
        let env = shims.apply(to: ["PATH": "/usr/bin:/bin", "HOME": "/h"], enabled: true)
        #expect(env["PATH"] == rig.dir.path + ":/usr/bin:/bin")
        #expect(env["HOME"] == "/h")
        for tool in ShimTool.allCases {
            #expect(rig.contents(tool) == ShimScript.render(tool: tool, xcslot: rig.binary.path))
            #expect(FileManager.default.isExecutableFile(atPath: rig.shim(tool).path))
        }
        // Idempotent.
        #expect(shims.apply(to: ["PATH": "/usr/bin:/bin"], enabled: true)["PATH"] == rig.dir.path + ":/usr/bin:/bin")
    }

    @Test func existingOccurrenceMovesToFrontWithoutDuplicate() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let shims = DaemonShims(directory: rig.dir, binary: rig.binary)
        let env = shims.apply(to: ["PATH": "/opt/bin:\(rig.dir.path):/usr/bin:\(rig.dir.path)"], enabled: true)
        #expect(env["PATH"] == "\(rig.dir.path):/opt/bin:/usr/bin")
    }

    @Test func missingPathGetsSystemDefaults() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = DaemonShims(directory: rig.dir, binary: rig.binary).apply(to: [:], enabled: true)
        #expect(env["PATH"] == rig.dir.path + ":/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func disabledAfterEnabledRemovesDirectoryAndLeavesPath() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let shims = DaemonShims(directory: rig.dir, binary: rig.binary)
        _ = shims.apply(to: ["PATH": "/usr/bin"], enabled: true)
        #expect(rig.exists(rig.dir))
        let env = shims.apply(to: ["PATH": "/usr/bin"], enabled: false)
        #expect(env == ["PATH": "/usr/bin"])
        #expect(!rig.exists(rig.dir))
    }

    @Test func noBinaryInstallsNothingAndRemovesOldShims() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = DaemonShims(directory: rig.dir, binary: nil).apply(to: ["PATH": "/usr/bin"], enabled: true)
        #expect(env == ["PATH": "/usr/bin"])
        #expect(!rig.exists(rig.dir))
        _ = DaemonShims(directory: rig.dir, binary: rig.binary).apply(to: [:], enabled: true)
        _ = DaemonShims(directory: rig.dir, binary: nil).apply(to: [:], enabled: true)
        #expect(!rig.exists(rig.dir))
    }

    @Test func binaryPathChangeRewritesShims() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = DaemonShims(directory: rig.dir, binary: rig.binary).apply(to: [:], enabled: true)
        let moved = rig.temp.url.appending(path: "other/xcslot")
        try Rig.makeExecutable(moved)
        _ = DaemonShims(directory: rig.dir, binary: moved).apply(to: [:], enabled: true)
        #expect(rig.contents(.swift) == ShimScript.render(tool: .swift, xcslot: moved.path))
        #expect(rig.contents(.xcodebuild) == ShimScript.render(tool: .xcodebuild, xcslot: moved.path))
    }

    @Test func symlinkedBinaryEmbedsItsRealPath() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let link = rig.temp.url.appending(path: "link-xcslot")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: rig.binary)
        _ = DaemonShims(directory: rig.dir, binary: link).apply(to: [:], enabled: true)
        #expect(rig.contents(.swift) == ShimScript.render(tool: .swift, xcslot: rig.binary.path))
    }

    @Test func foreignFileLeavesPathAndFileUntouched() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.dir, withIntermediateDirectories: true)
        let foreign = Data("#!/bin/sh\necho mine\n".utf8)
        try foreign.write(to: rig.shim(.swift))
        let shims = DaemonShims(directory: rig.dir, binary: rig.binary)
        let env = shims.apply(to: ["PATH": "/usr/bin"], enabled: true)
        #expect(env == ["PATH": "/usr/bin"])
        #expect(try Data(contentsOf: rig.shim(.swift)) == foreign)
        #expect(!rig.exists(rig.shim(.xcodebuild)))
        // Still refused (and still safe) on the next launch.
        #expect(shims.apply(to: ["PATH": "/usr/bin"], enabled: true) == ["PATH": "/usr/bin"])
        // Disabling never deletes the foreign file.
        _ = shims.apply(to: [:], enabled: false)
        #expect(try Data(contentsOf: rig.shim(.swift)) == foreign)
    }

    @Test func concurrentAppliesAllSucceed() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let shims = DaemonShims(directory: rig.dir, binary: rig.binary)
        let paths = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<16 { group.addTask { shims.apply(to: ["PATH": "/usr/bin"], enabled: true)["PATH"] } }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }
        #expect(paths.allSatisfy { $0 == rig.dir.path + ":/usr/bin" })
        #expect(rig.contents(.swift) == ShimScript.render(tool: .swift, xcslot: rig.binary.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: rig.dir.path).filter { $0.hasSuffix(".tmp") }
        #expect(leftovers.isEmpty)
    }
}
