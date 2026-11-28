import Foundation
@testable import Slots
import SlotsClient
import Testing

@Suite(.timeLimit(.minutes(1))) struct VMImagePlanTests {
    private let version = "Xcode 27.2\nBuild version 27C5001\n"

    private func entry(_ source: String, _ name: String, _ size: Int = 85) -> VMImagePlan.Entry {
        VMImagePlan.Entry(source: source, name: name, sizeGB: size)
    }

    @Test func namesAndTheSourceComeFromXcodebuildsVersion() {
        #expect(VMImagePlan.xcodeVersion(versionOutput: version) == "27.2")
        #expect(VMImagePlan.sourceRef(tag: "27.2") == "ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2")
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

    private static func xcode(_ version: String, _ build: String, beta: Bool = false, number: Int? = nil) -> InstalledXcode {
        InstalledXcode(path: "/A/Xcode-\(build).app", version: version, build: build, beta: beta, betaNumber: number)
    }

    /// ADR 0031: `update` keeps the image of every installed Xcode (and the one it builds), deletes unlocked `.tmp`
    /// leftovers of any build, and never touches non-golden VMs.
    @Test func updateDeletesOnlyImagesOfNoInstalledXcode() {
        let names = [
            "xcslot-golden-27C5001", "xcslot-golden-27B52", "xcslot-golden-26A1", "xcslot-golden-26B2", "xcslot-golden-25A1.tmp",
            "xcslot-golden-27B52.tmp", "xcslot-keep-vm1", "xcslot-run-vm2", "percolator-golden",
        ]
        let keep = VMImagePlan.keptBuilds(installed: [Self.xcode("27.1", "27B52"), Self.xcode("27.3", "27C5050a", beta: true)], building: "27C5001")
        #expect(keep == ["27B52", "27C5050a", "27C5001"])
        let plan = VMImagePlan.updatePlan(names: names, keep: keep, inUse: ["xcslot-golden-26B2"])
        #expect(plan.delete == ["xcslot-golden-25A1.tmp", "xcslot-golden-26A1", "xcslot-golden-27B52.tmp"])
        #expect(plan.inUse == ["xcslot-golden-26B2"])
    }

    /// No Xcode found, or one whose build can't be read: nothing proves an image unneeded, so every finished one stays.
    @Test func anUnknownInventoryKeepsEveryFinishedImage() {
        #expect(VMImagePlan.keptBuilds(installed: [], building: "27C5001") == nil)
        #expect(VMImagePlan.keptBuilds(installed: [Self.xcode("27.2", "27C5001"), Self.xcode("27.1", "")], building: "27C5001") == nil)
        let plan = VMImagePlan.updatePlan(names: ["xcslot-golden-26A1", "xcslot-golden-25A1.tmp"], keep: nil, inUse: [])
        #expect(plan.delete == ["xcslot-golden-25A1.tmp"])
        #expect(plan.inUse.isEmpty)
    }

    @Test func aTemporaryCloneIsInUseWithItsImage() {
        let plan = VMImagePlan.updatePlan(names: ["xcslot-golden-26A1.tmp"], keep: ["27C5001"], inUse: ["xcslot-golden-26A1"])
        #expect(plan.delete.isEmpty)
        #expect(plan.inUse == ["xcslot-golden-26A1.tmp"])
        #expect(VMImagePlan.lockedImage(of: "xcslot-golden-26A1.tmp") == "xcslot-golden-26A1")
    }

    /// Cirrus tags: `27`, `27.2`, `27-beta-6` (a beta of X.0); a later beta keeps its minor (`27.3-beta-2`).
    @Test func eachXcodeMapsToItsRegistryTag() {
        #expect(VMImagePlan.tag(for: Self.xcode("27.0", "27A1")) == "27")
        #expect(VMImagePlan.tag(for: Self.xcode("27.0.0", "27A1")) == "27")
        #expect(VMImagePlan.tag(for: Self.xcode("27.2", "27C1")) == "27.2")
        #expect(VMImagePlan.tag(for: Self.xcode("27.2.1", "27C2")) == "27.2.1")
        #expect(VMImagePlan.tag(for: Self.xcode("27.0", "27A5050f", beta: true, number: 6)) == "27-beta-6")
        #expect(VMImagePlan.tag(for: Self.xcode("27.3", "27C5050a", beta: true, number: 2)) == "27.3-beta-2")
        #expect(VMImagePlan.tag(for: Self.xcode("27.3", "27C5050a", beta: true)) == nil)
        for version in ["", "beta", "27.x", "27..2"] {
            #expect(VMImagePlan.tag(for: Self.xcode(version, "27C1")) == nil, "\(version)")
        }
    }

    @Test func theSourceCheckFindsTheTagOrSaysWhichOnesExist() {
        let tags = ["latest", "27.2", "27", "27-beta-6", "27.1"]
        #expect(VMImagePlan.checkSource(xcode: Self.xcode("27.2", "27C1"), tags: tags) == .found(VMImagePlan.sourceRef(tag: "27.2")))
        #expect(VMImagePlan.checkSource(xcode: Self.xcode("27.0", "27A5", beta: true, number: 6), tags: tags)
            == .found("ghcr.io/cirruslabs/macos-golden-gate-xcode:27-beta-6"))
        let missing = SlotsVMImageSource(
            xcodeVersion: "27.3", xcodeBuild: "27C5050a", beta: true, betaNumber: 2, tag: "27.3-beta-2",
            repository: VMImagePlan.sourceRepository, tags: ["27", "27-beta-6", "27.1", "27.2", "latest"],
            hint: "pass --source <ref> (an image of Xcode 27C5050a), e.g. \(VMImagePlan.sourceRepository):<tag>"
        )
        #expect(VMImagePlan.checkSource(xcode: Self.xcode("27.3", "27C5050a", beta: true, number: 2), tags: tags) == .missing(missing))
        // No readable tag: refused before any download, whatever the registry holds.
        guard case .missing(let unknown) = VMImagePlan.checkSource(xcode: Self.xcode("27.3", "27C5050a", beta: true), tags: tags) else {
            Issue.record("a beta without its number has no tag")
            return
        }
        #expect(unknown.tag == nil && unknown.tags.count == 5)
        // Registry unreachable (nil): fail open with the mapped tag; no tag at all still refuses.
        #expect(VMImagePlan.checkSource(xcode: Self.xcode("27.4", "27D1"), tags: nil) == .found(VMImagePlan.sourceRef(tag: "27.4")))
        guard case .missing(let offline) = VMImagePlan.checkSource(xcode: Self.xcode("", "27D1"), tags: nil) else {
            Issue.record("no version, no tag")
            return
        }
        #expect(offline.tags.isEmpty)
    }

    @Test func registryTagListsAndTheirNextPagesParse() {
        #expect(VMImagePlan.parse(tagList: Data(#"{"name":"cirruslabs/x","tags":["27","latest"]}"#.utf8)) == ["27", "latest"])
        #expect(VMImagePlan.parse(tagList: Data(#"{"name":"cirruslabs/x","tags":null}"#.utf8)) == [])
        #expect(VMImagePlan.parse(tagList: Data("<html>".utf8)) == nil)
        #expect(VMImagePlan.parse(tokenResponse: Data(#"{"token":"abc"}"#.utf8)) == "abc")
        #expect(VMImagePlan.parse(tokenResponse: Data("{}".utf8)) == nil)
        #expect(VMImagePlan.nextPage(link: #"</v2/cirruslabs/x/tags/list?last=27&n=100>; rel="next""#)
            == "https://ghcr.io/v2/cirruslabs/x/tags/list?last=27&n=100")
        #expect(VMImagePlan.nextPage(link: nil) == nil)
        #expect(VMImagePlan.nextPage(link: #"<https://evil.example/x>; rel="next""#) == nil)
        #expect(VMImagePlan.nextPage(link: #"</v2/x>; rel="prev""#) == nil)
        #expect(VMImagePlan.nextPage(link: #"</v2/r/tags/list?last=a>; rel="prev", </v2/r/tags/list?last=z>; rel="next""#)
            == "https://ghcr.io/v2/r/tags/list?last=z")
    }

    @Test func tagsAreReadWithAnAnonymousTokenPageByPage() {
        let list = "https://ghcr.io/v2/cirruslabs/macos-golden-gate-xcode/tags/list"
        var calls: [String] = []
        let tags = VMImagePlan.readTags { url, token in
            calls.append("\(url.absoluteString) \(token ?? "-")")
            switch url.absoluteString {
            case "https://ghcr.io/token?scope=repository:cirruslabs/macos-golden-gate-xcode:pull": return (Data(#"{"token":"t1"}"#.utf8), nil)
            case "\(list)?n=1000": return (Data(#"{"tags":["27","27.1"]}"#.utf8), #"</v2/cirruslabs/macos-golden-gate-xcode/tags/list?last=27.1&n=1000>; rel="next""#)
            case "\(list)?last=27.1&n=1000": return (Data(#"{"tags":["latest"]}"#.utf8), nil)
            default: return nil
            }
        }
        #expect(tags == ["27", "27.1", "latest"])
        #expect(calls.map { $0.split(separator: " ").last.map(String.init) } == ["-", "t1", "t1"])
    }

    @Test func anyFailedStepOrEndlessPagesReadsAsUnknownTags() {
        #expect(VMImagePlan.readTags { _, _ in nil } == nil)
        #expect(VMImagePlan.readTags { url, _ in url.path == "/token" ? (Data("{}".utf8), nil) : nil } == nil)
        #expect(VMImagePlan.readTags { url, _ in url.path == "/token" ? (Data(#"{"token":"t"}"#.utf8), nil) : (Data("<html>".utf8), nil) } == nil)
        var pages = 0
        let endless = VMImagePlan.readTags { url, _ in
            if url.path == "/token" { return (Data(#"{"token":"t"}"#.utf8), nil) }
            pages += 1
            return (Data(#"{"tags":["x"]}"#.utf8), #"</v2/cirruslabs/macos-golden-gate-xcode/tags/list?last=x>; rel="next""#)
        }
        #expect(endless == nil)
        #expect(pages == VMImagePlan.maxTagPages)
    }

    /// `--xcode <version|build|path>` names an installed Xcode as `.xcode-version` does; a path need not be listed.
    @Test func theXcodeArgumentNamesAnInstalledXcode() {
        let installed = [
            Self.xcode("27.3", "27C5050a", beta: true, number: 2), Self.xcode("27.2", "27C5001"), Self.xcode("27.1", "27B52"),
        ]
        let unlisted = InstalledXcode(path: "/B/Xcode.app", version: "26.4", build: "26E1")
        func resolve(_ text: String) -> String? {
            VMImagePlan.xcode(matching: text, in: installed) { $0 == "/B/Xcode.app" ? unlisted : nil }?.build
        }
        #expect(resolve("27.2") == "27C5001")
        #expect(resolve("27") == "27C5001")
        #expect(resolve("27B52") == "27B52")
        #expect(resolve("27.3 beta 2") == "27C5050a")
        #expect(resolve("/A/Xcode-27B52.app") == "27B52")
        #expect(resolve("/A/Xcode-27B52.app/Contents/Developer/") == "27B52")
        #expect(resolve("/B/Xcode.app") == "26E1")
        for none in ["28.0", "26A1", "junk", "/C/Xcode.app", "/Library/Developer/CommandLineTools"] {
            #expect(resolve(none) == nil, "\(none)")
        }
    }

    /// No `--xcode`: the build `xcodebuild -version` reports, with the installed bundle's beta facts when it is listed.
    @Test func theActiveXcodeComesFromXcodebuildsVersion() {
        var active = Self.xcode("27.3", "27C5050a", beta: true, number: 2)
        active.active = true
        let other = Self.xcode("27.3", "27C5050a", beta: true)
        let listed = VMImagePlan.activeXcode(versionOutput: "Xcode 27.3\nBuild version 27C5050a\n", installed: [other, active])
        #expect(listed == active)
        let unlisted = VMImagePlan.activeXcode(versionOutput: version, installed: [other])
        #expect(unlisted == InstalledXcode(path: "", version: "27.2", build: "27C5001"))
        let prerelease = VMImagePlan.activeXcode(versionOutput: "Xcode 28.0\nBuild version 28A5001d\n", installed: [])
        #expect(prerelease?.beta == true && prerelease?.betaNumber == nil)
        #expect(VMImagePlan.activeXcode(versionOutput: "no Xcode", installed: [active]) == nil)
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
        #expect(try parse(["status", "--xcode", "27.2", "--json"]) == .vmImage(.status(json: true, xcode: "27.2")))
        #expect(try parse(["create", "--xcode", "/A/Xcode.app", "--json", "--api", "1"])
            == .vmImage(.create(VMImagePlan.Options(xcode: "/A/Xcode.app", json: true, api: 1))))
        #expect(try parse(["delete"]) == .vmImage(.delete(build: nil)))
        #expect(try parse(["delete", "26A1"]) == .vmImage(.delete(build: "26A1")))
        #expect(try parse(["stage", "--x"]) == .vmImage(.stage(["--x"])))
    }

    @Test(arguments: [
        [], ["bogus"], ["create", "--cpu", "0"], ["create", "--memory", "x"], ["create", "--source"], ["create", "extra"],
        ["create", "--source", "-x"], ["status", "--cpu", "1"], ["delete", "a", "b"], ["delete", "../x"], ["delete", "--json"],
        ["create", "--xcode"], ["create", "--xcode", "-x"], ["create", "--xcode", ""], ["update", "--api", "1"],
        ["create", "--json", "--api", "0"], ["status", "--xcode"], ["delete", "--xcode", "27.2"],
    ])
    func aBadCommandLineIsAUsageError(_ arguments: [String]) {
        #expect(throws: UsageError.self) { try CLIParse.parse(["vm", "image"] + arguments, environment: [:]) }
    }
}
