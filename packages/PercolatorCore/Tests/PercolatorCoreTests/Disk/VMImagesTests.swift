import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The daemon's calls to `xcslot vm image` (#1044), over a scripted runner.
@Suite(.timeLimit(.minutes(1))) struct VMImagesTests {
    final class Runner: CommandRunning {
        struct Call: Equatable {
            var arguments: [String]
            var environment: [String: String]?
            var timeout: Duration?
        }

        private let state: Mutex<(calls: [Call], reply: Result<CommandResult, CommandTimedOut>)>

        init(_ stdout: String = "", status: Int32 = 0, stderr: String = "") {
            state = Mutex(([], .success(CommandResult(status: status, stdout: stdout, stderr: stderr))))
        }

        init(timingOut: Duration) { state = Mutex(([], .failure(CommandTimedOut(timeout: timingOut)))) }

        var calls: [Call] { state.withLock { $0.calls } }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            try state.withLock {
                $0.calls.append(Call(arguments: arguments, environment: environment, timeout: timeout))
                return $0.reply
            }.get()
        }
    }

    private func images(_ runner: Runner) -> XcslotVMImages {
        XcslotVMImages(binary: URL(filePath: "/opt/xcslot"), environment: { ["PATH": "/p"] }, runner: runner)
    }

    private static func status(tart: Bool = true, currentBuild: String? = "27C1") -> String {
        let build = currentBuild.map { #","currentBuild":"\#($0)""# } ?? ""
        return #"{"current":true,"tart":\#(tart),"tartVersion":"2","images":["#
            + #"{"name":"xcslot-golden-26A1","build":"26A1","sizeBytes":80},"#
            + #"{"name":"xcslot-golden-27C1","build":"27C1","sizeBytes":85}]\#(build)}"#
    }

    @Test func theImagesComeFromStatusWithinTenSeconds() async {
        let runner = Runner(Self.status())
        #expect(await images(runner).images() == [
            DiskVMImage(build: "26A1", name: "xcslot-golden-26A1", sizeBytes: 80, current: false),
            DiskVMImage(build: "27C1", name: "xcslot-golden-27C1", sizeBytes: 85, current: true),
        ])
        #expect(runner.calls == [
            Runner.Call(arguments: ["vm", "image", "status", "--json"], environment: ["PATH": "/p"], timeout: .seconds(10))
        ])
    }

    @Test func anUnknownCurrentBuildMarksNeither() async {
        let list = await images(Runner(Self.status(currentBuild: nil))).images()
        #expect(list?.map(\.current) == [nil, nil])
    }

    @Test func noTartOrNoImagesIsAnEmptyList() async {
        #expect(await images(Runner(Self.status(tart: false))).images() == [])
        #expect(await images(Runner(#"{"current":false,"tart":true,"tartVersion":null,"images":[]}"#)).images() == [])
    }

    /// Couldn't tell: never read as "no such image".
    @Test func aFailureIsUnknown() async {
        #expect(await images(Runner(Self.status(), status: 1)).images() == nil)
        #expect(await images(Runner("not json")).images() == nil)
        #expect(await images(Runner(timingOut: .seconds(10))).images() == nil)
    }

    @Test func deleteNamesTheBuild() async {
        let runner = Runner()
        #expect(await images(runner).delete(build: "26A1") == nil)
        #expect(runner.calls.map(\.arguments) == [["vm", "image", "delete", "26A1"]])
        #expect(runner.calls.first?.timeout == .seconds(330))
    }

    @Test func aRefusedDeleteGivesXcslotsReason() async {
        let busy = Runner(status: 1, stderr: "noise\nxcslot: vm image delete failed: xcslot-golden-26A1 is in use\n\n")
        #expect(await images(busy).delete(build: "26A1") == "xcslot-golden-26A1 is in use")
        #expect(await images(Runner(status: 1)).delete(build: "26A1") == "xcslot couldn't delete the image")
        #expect(await images(Runner(timingOut: .seconds(330))).delete(build: "26A1") == "Deleting the image took too long")
    }

    @Test func anXcslotThatCantStartIsNoItemAndARefusal() async {
        let gone = XcslotVMImages(binary: URL(filePath: "/nonexistent/xcslot"), environment: { [:] })
        #expect(await gone.images() == nil)
        #expect(await gone.delete(build: "26A1") == "xcslot couldn't delete the image")
    }

    @Test func aBuildThatIsNoBuildNeverReachesXcslot() async {
        let runner = Runner()
        for build in ["", "--all", "26A1 x", "../x"] {
            #expect(await images(runner).delete(build: build) == "Not an Xcode build", "\(build)")
        }
        #expect(runner.calls.isEmpty)
    }
}
