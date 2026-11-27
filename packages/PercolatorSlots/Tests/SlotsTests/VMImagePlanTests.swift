import Foundation
@testable import Slots
import Testing

@Suite(.timeLimit(.minutes(1))) struct VMImagePlanTests {
    private let version = "Xcode 27.2\nBuild version 27C5001\n"

    private func entry(_ source: String, _ name: String, _ size: Int = 85) -> VMImagePlan.Entry {
        VMImagePlan.Entry(source: source, name: name, sizeGB: size)
    }

    @Test func namesAndTheSourceComeFromXcodebuildsVersion() {
        #expect(VMImagePlan.xcodeVersion(versionOutput: version) == "27.2")
        #expect(VMImagePlan.sourceRef(xcodeVersion: "27.2") == "ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2")
        #expect(VMImagePlan.name(build: "27C5001") == "xcslot-golden-27C5001")
        #expect(VMImagePlan.temporaryName(build: "27C5001") == "xcslot-golden-27C5001.tmp")
    }

    @Test(arguments: ["", "Build version 27C5001", "Xcode ", "Xcode 27.2 beta; rm -rf /"])
    func anUnusableVersionLineIsNoVersion(_ output: String) {
        #expect(VMImagePlan.xcodeVersion(versionOutput: output) == nil)
    }

    @Test func onlyFinishedGoldenImagesCount() {
        #expect(VMImagePlan.build(ofImage: "xcslot-golden-27C5001") == "27C5001")
        for name in ["xcslot-golden-27C5001.tmp", "xcslot-keep-vm3", "percolator-golden", "xcslot-golden-"] {
            #expect(VMImagePlan.build(ofImage: name) == nil)
        }
    }

    @Test func tartListIsReadFromItsJSON() {
        let json = #"""
        [{"Accessed":"2026-11-27T12:11:15Z","Running":false,"Disk":140,"Name":"xcslot-golden-27C5001","State":"stopped",
          "Size":89,"Source":"local","Extra":1}]
        """#
        #expect(VMImagePlan.parse(tartList: Data(json.utf8)) == [entry("local", "xcslot-golden-27C5001", 89)])
        #expect(VMImagePlan.parse(tartList: Data("Source Name".utf8)) == nil)
    }

    @Test func imagesAreTheLocalGoldenOnesWithTheirSize() {
        let images = VMImagePlan.images([
            entry("local", "xcslot-golden-27C5001", 89), entry("local", "xcslot-golden-26A1", 80), entry("local", "xcslot-keep-vm1"),
            entry("local", "xcslot-golden-27C5001.tmp"), entry("OCI", "xcslot-golden-99"),
        ])
        #expect(images == [
            VMImagePlan.Image(name: "xcslot-golden-26A1", build: "26A1", sizeBytes: 80_000_000_000),
            VMImagePlan.Image(name: "xcslot-golden-27C5001", build: "27C5001", sizeBytes: 89_000_000_000),
        ])
    }

    @Test func updateDeletesOtherGoldenImagesButNeverOnesInUseOrKept() {
        let names = [
            "xcslot-golden-27C5001", "xcslot-golden-26A1", "xcslot-golden-26B2", "xcslot-golden-25A1.tmp", "xcslot-keep-vm1",
            "xcslot-run-vm2", "percolator-golden",
        ]
        let plan = VMImagePlan.updatePlan(names: names, currentBuild: "27C5001", inUse: ["xcslot-golden-26B2"])
        #expect(plan.delete == ["xcslot-golden-25A1.tmp", "xcslot-golden-26A1"])
        #expect(plan.inUse == ["xcslot-golden-26B2"])
    }

    @Test func aTemporaryCloneIsInUseWithItsImage() {
        let plan = VMImagePlan.updatePlan(
            names: ["xcslot-golden-26A1.tmp"], currentBuild: "27C5001", inUse: ["xcslot-golden-26A1"]
        )
        #expect(plan.delete.isEmpty)
        #expect(plan.inUse == ["xcslot-golden-26A1.tmp"])
        #expect(VMImagePlan.lockedImage(of: "xcslot-golden-26A1.tmp") == "xcslot-golden-26A1")
    }

    @Test func pulledRowsAreTheRefAndOnlyTheDigestsThisPullAdded() {
        let ref = "ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2", repo = "ghcr.io/cirruslabs/macos-golden-gate-xcode"
        let before = [entry("OCI", "\(repo):27.1"), entry("OCI", "\(repo)@sha256:old")]
        let after = before + [
            entry("OCI", ref), entry("OCI", "\(repo)@sha256:new"), entry("OCI", "ghcr.io/other/image@sha256:new"),
        ]
        #expect(VMImagePlan.pulledRows(ref: ref, before: before, after: after) == [ref, "\(repo)@sha256:new"])
    }

    @Test func pulledRowsOfADigestRefAndARegistryPort() {
        let ref = "host:5000/img@sha256:abc"
        #expect(VMImagePlan.pulledRows(ref: ref, before: [], after: [entry("OCI", ref)]) == [ref])
        let tagless = "host:5000/img"
        #expect(VMImagePlan.pulledRows(
            ref: tagless, before: [], after: [entry("OCI", "host:5000/img@sha256:a"), entry("OCI", "host:5000/imgs@sha256:b")]
        ) == ["host:5000/img@sha256:a"])
    }

    @Test func freeSpaceUnder150GBIsRefusedWithTheNumbers() throws {
        #expect(VMImagePlan.spaceShortfall(free: 150_000_000_000) == nil)
        let why = try #require(VMImagePlan.spaceShortfall(free: 149_400_000_000))
        #expect(why.contains("150 GB") && why.contains("149 GB"), "\(why)")
    }

    @Test func statusEncodesTheContractIncludingANullVersion() throws {
        let status = VMImagePlan.Status(
            tart: false, tartVersion: nil,
            images: [VMImagePlan.Image(name: "xcslot-golden-26A1", build: "26A1", sizeBytes: 80_000_000_000)], current: false
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        #expect(String(decoding: try encoder.encode(status), as: UTF8.self) == #"""
        {"current":false,"currentBuild":null,"images":[{"build":"26A1","name":"xcslot-golden-26A1","sizeBytes":80000000000}],"tart":false,"tartVersion":null}
        """#)
        var known = status
        known.currentBuild = "27C1"
        #expect(String(decoding: try encoder.encode(known), as: UTF8.self).contains(#""currentBuild":"27C1""#))
        // An older `xcslot`'s answer.
        let older = #"{"current":false,"images":[],"tart":true,"tartVersion":null}"#
        #expect(try JSONDecoder().decode(VMImagePlan.Status.self, from: Data(older.utf8)).currentBuild == nil)
    }

    @Test func theCommandLineParses() throws {
        func parse(_ arguments: [String]) throws -> CLICommand { try CLIParse.parse(["vm", "image"] + arguments, environment: [:]) }
        #expect(try parse(["create"]) == .vmImage(.create(VMImagePlan.Options())))
        #expect(try parse(["update", "--cpu", "6", "--memory", "12288", "--source", "a/b:1"])
            == .vmImage(.update(VMImagePlan.Options(source: "a/b:1", cpu: 6, memory: 12288))))
        #expect(try parse(["status"]) == .vmImage(.status(json: false)))
        #expect(try parse(["status", "--json"]) == .vmImage(.status(json: true)))
        #expect(try parse(["delete"]) == .vmImage(.delete(build: nil)))
        #expect(try parse(["delete", "26A1"]) == .vmImage(.delete(build: "26A1")))
        #expect(try parse(["stage", "--x"]) == .vmImage(.stage(["--x"])))
    }

    @Test(arguments: [
        [], ["bogus"], ["create", "--cpu", "0"], ["create", "--memory", "x"], ["create", "--source"], ["create", "extra"],
        ["create", "--source", "-x"], ["status", "--cpu", "1"], ["delete", "a", "b"], ["delete", "../x"], ["delete", "--json"],
    ])
    func aBadCommandLineIsAUsageError(_ arguments: [String]) {
        #expect(throws: UsageError.self) { try CLIParse.parse(["vm", "image"] + arguments, environment: [:]) }
    }
}
