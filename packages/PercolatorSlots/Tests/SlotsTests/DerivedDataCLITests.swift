import Foundation
@testable import Slots
import SlotsClient
import Testing

/// `xcslot run` records a queued `xcodebuild`'s DerivedData folder; `xcslot derived-data delete` reclaims it (#1221).
@Suite(.timeLimit(.minutes(1))) struct DerivedDataCLITests {
    func checkout(_ box: CLISandbox, _ name: String) throws -> URL {
        let url = box.dir.appending(path: name)
        try FileManager.default.createDirectory(at: url.appending(path: ".git"), withIntermediateDirectories: true)
        return url
    }

    func build(_ box: CLISandbox, in cwd: URL, env: [String: String] = [:]) async throws -> Int32? {
        let xcodebuild = try box.fakeXcodebuild()
        let derived = box.dir.appending(path: "DerivedData").path
        return try await box.run(
            ["run", "--", xcodebuild, "-c", "exit 0", "build", "-project", "App.xcodeproj"], cwd: cwd,
            env: ["XCSLOT_DERIVED_DATA_ROOT": derived].merging(env) { $1 }
        ).status
    }

    /// The folder the run recorded, made as Xcode would (its `info.plist` naming the project).
    func materialize(_ entry: DerivedDataRegistry.Entry, workspace: String) throws -> URL {
        let folder = URL(fileURLWithPath: entry.folder)
        try FileManager.default.createDirectory(at: folder.appending(path: "Build"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["WorkspacePath": workspace], format: .xml, options: 0)
            .write(to: folder.appending(path: "info.plist"))
        return folder
    }

    @Test func aQueuedBuildIsRecordedAndReclaimedOnceItsCheckoutIsGone() async throws {
        let box = try CLISandbox()
        let wt = try checkout(box, "wt")
        #expect(try await build(box, in: wt) == 0)
        let entries = box.store.derivedData.entries()
        #expect(entries.map(\.checkout) == [SimAPI.canonical(wt.path)])
        let entry = try #require(entries.first)
        #expect(entry.folder.hasPrefix(box.dir.appending(path: "DerivedData").path + "/App-"), "\(entry.folder)")
        let folder = try materialize(entry, workspace: wt.path + "/App.xcodeproj")

        let env = ["XCSLOT_DERIVED_DATA_ROOT": box.dir.appending(path: "DerivedData").path]
        let (kept, keptJob) = try await box.run(["derived-data", "delete", "--json", "--gone"], env: env)
        #expect(kept == 0)
        #expect(keptJob.stdout.contains(#""deleted":[]"#), "a live checkout keeps its DerivedData: \(keptJob.stdout)")
        #expect(FileManager.default.fileExists(atPath: folder.path))

        try FileManager.default.removeItem(at: wt)
        let (status, job) = try await box.run(["derived-data", "delete", "--json", "--gone", "--api", "1"], env: env)
        #expect(status == 0)
        let reply = SlotsSimReply<SlotsDerivedDataChanges>.decode(Data(job.stdout.utf8), kind: SlotsDerivedDataChanges.kind)
        #expect(reply == .value(SlotsDerivedDataChanges(deleted: [entry.folder])))
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(box.store.derivedData.entries().isEmpty)
    }

    @Test func theCheckoutVariableNamesTheCheckoutOfAFolderWithoutGit() async throws {
        let box = try CLISandbox()
        let session = try checkout(box, "session")
        let plain = box.dir.appending(path: "plain")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        #expect(try await build(box, in: plain, env: ["XCSLOT_CHECKOUT": session.path]) == 0)
        #expect(box.store.derivedData.entries().map(\.checkout) == [SimAPI.canonical(session.path)])
    }

    /// A session builds a throwaway worktree beside its own checkout or nested in it: reclaimed once that worktree is
    /// gone, while the session's checkout lives on.
    @Test(arguments: ["baseline", "session/.claude/worktrees/x"])
    func aSessionsBuildInAnotherCheckoutIsReclaimedWithThatCheckout(_ name: String) async throws {
        let box = try CLISandbox()
        let session = try checkout(box, "session")
        let other = try checkout(box, name)
        #expect(try await build(box, in: other, env: ["XCSLOT_CHECKOUT": session.path]) == 0)
        let entry = try #require(box.store.derivedData.entries().first)
        #expect(entry.checkout == SimAPI.canonical(other.path))
        let folder = try materialize(entry, workspace: other.path + "/App.xcodeproj")

        try FileManager.default.removeItem(at: other)
        let (status, _) = try await box.run(
            ["derived-data", "delete", "--json", "--gone"],
            env: ["XCSLOT_DERIVED_DATA_ROOT": box.dir.appending(path: "DerivedData").path])
        #expect(status == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func insideDeletesByWorkspaceWithoutARecord() async throws {
        let box = try CLISandbox()
        let wt = try checkout(box, "wt")
        let folder = try materialize(
            DerivedDataRegistry.Entry(folder: box.dir.appending(path: "DerivedData/Tool-x").path, checkout: "", recordedAt: Date()),
            workspace: wt.path + "/Tool.xcworkspace")
        let (status, job) = try await box.run(
            ["derived-data", "delete", "--json", "--inside", "wt"], cwd: box.dir,
            env: ["XCSLOT_DERIVED_DATA_ROOT": box.dir.appending(path: "DerivedData").path])
        #expect(status == 0)
        #expect(job.stdout.contains(folder.lastPathComponent), "\(job.stdout)")
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// `/`, the home folder or anything holding the DerivedData root holds every workspace: refused, nothing deleted.
    @Test func insideRefusesFoldersThatHoldEverything() async throws {
        let box = try CLISandbox()
        let root = box.dir.appending(path: "DerivedData")
        let folder = try materialize(
            DerivedDataRegistry.Entry(folder: root.appending(path: "App-x").path, checkout: "", recordedAt: Date()),
            workspace: box.dir.path + "/wt/App.xcodeproj")
        let env = ["XCSLOT_DERIVED_DATA_ROOT": root.path, "HOME": box.home.path]
        for path in ["/", box.home.path, box.dir.path, root.path] {
            #expect(try await box.run(["derived-data", "delete", "--json", "--inside", path], env: env).status == 64, "\(path)")
        }
        #expect(FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func anUnsupportedApiIsRefused() async throws {
        let box = try CLISandbox()
        #expect(try await box.run(["derived-data", "delete", "--json", "--gone", "--api", "99"]).status == 64)
        #expect(try await box.run(["derived-data", "delete", "--gone"]).status == 64)
    }
}
