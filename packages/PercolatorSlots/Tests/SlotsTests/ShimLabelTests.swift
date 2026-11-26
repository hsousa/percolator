import Foundation
import Testing

@testable import Slots

@Suite(.timeLimit(.minutes(1)))
struct ShimLabelTests {
    private func xcodebuild(_ arguments: String...) -> String? {
        ShimLabel.make(command: ["/usr/bin/xcodebuild"] + arguments, directory: "/work/wt-01", root: "/work/wt-01")
    }

    private func swift(_ arguments: String..., in directory: String = "/work/wt-01") -> String? {
        ShimLabel.make(command: ["/usr/bin/swift"] + arguments, directory: directory, root: "/work/wt-01")
    }

    // MARK: - xcrun

    /// The same build behind `xcrun` keeps one history key.
    @Test func xcrunTakesTheWrappedToolsLabel() {
        let wrapped = ShimLabel.make(
            command: ["/usr/bin/xcrun", "--sdk", "macosx", "xcodebuild", "-scheme", "App", "test"], directory: "/work/wt-01",
            root: "/work/wt-01"
        )
        #expect(wrapped == xcodebuild("-scheme", "App", "test"))
        #expect(ShimLabel.make(command: ["xcrun", "-r", "swift", "build"], directory: "/work/wt-01", root: "/work/wt-01") == "swift build")
        #expect(ShimLabel.make(command: ["xcrun", "simctl", "list"], directory: "/work/wt-01", root: "/work/wt-01") == nil)
    }

    // MARK: - xcodebuild

    @Test func xcodebuildNamesActionsSchemeAndPlatform() {
        #expect(
            xcodebuild("test", "-scheme", "App", "-destination", "platform=iOS Simulator,name=iPhone 17")
                == "xcodebuild test App iphonesimulator"
        )
        #expect(
            xcodebuild("-scheme", "App", "-configuration", "Release", "-destination", "platform=macOS", "clean", "build")
                == "xcodebuild clean build App macosx Release"
        )
    }

    @Test func xcodebuildIgnoresFlagOrderPathsDeviceIDsAndNoise() {
        let first = xcodebuild(
            "-project", "/work/wt-01/App.xcodeproj", "-scheme", "App", "-destination", "platform=iOS Simulator,id=AAAA-1111",
            "-derivedDataPath", "/tmp/a", "-resultBundlePath", "/tmp/a.xcresult", "-jobs", "4", "test"
        )
        let second = xcodebuild(
            "test", "-quiet", "-destination", "id=BBBB-2222,platform=iOS Simulator", "-derivedDataPath", "/tmp/b",
            "CODE_SIGNING_ALLOWED=NO", "-scheme", "App", "-project", "/elsewhere/App.xcodeproj"
        )
        #expect(first == "xcodebuild test App iphonesimulator")
        #expect(second == first)
    }

    @Test func xcodebuildDiffersBySchemeActionPlatformConfigurationAndFilter() {
        let labels = [
            xcodebuild("build", "-scheme", "App"),
            xcodebuild("build", "-scheme", "Other"),
            xcodebuild("test", "-scheme", "App"),
            xcodebuild("build", "-scheme", "App", "-sdk", "iphonesimulator"),
            xcodebuild("build", "-scheme", "App", "-sdk", "iphoneos"),
            xcodebuild("build", "-scheme", "App", "-configuration", "Release"),
            xcodebuild("build", "-scheme", "App", "-only-testing:AppTests/A"),
            xcodebuild("build", "-scheme", "App", "-only-testing:AppTests/B"),
            xcodebuild("build", "-scheme", "App", "-skip-testing:AppTests/A"),
            xcodebuild("build", "-scheme", "App", "-testPlan", "Smoke"),
            xcodebuild("build", "-scheme", "App", "-enableAddressSanitizer", "YES"),
            xcodebuild("build", "-scheme", "App", "-enableThreadSanitizer", "YES"),
            xcodebuild("build", "-scheme", "App", "-enableUndefinedBehaviorSanitizer", "YES"),
            xcodebuild("build", "-scheme", "App", "-enableCodeCoverage", "YES"),
            xcodebuild("test-without-building", "-xctestrun", "/a/Smoke.xctestrun"),
            xcodebuild("test-without-building", "-xctestrun", "/a/Full.xctestrun"),
        ]
        #expect(labels.allSatisfy { $0 != nil })
        #expect(Set(labels).count == labels.count)
    }

    @Test func xcodebuildSDKAndDestinationSpellOnePlatform() {
        let expected = "xcodebuild build App iphonesimulator"
        #expect(xcodebuild("build", "-scheme", "App", "-sdk", "iphonesimulator27.0") == expected)
        #expect(xcodebuild("build", "-scheme", "App", "-destination", "generic/platform=iOS Simulator") == expected)
        #expect(
            xcodebuild("build", "-scheme", "App", "-sdk", "/Xcode.app/Platforms/SDKs/iPhoneSimulator27.0.sdk") == expected
        )
        #expect(
            xcodebuild("build", "-scheme", "App", "-destination", "platform=macOS,variant=Mac Catalyst")
                == "xcodebuild build App maccatalyst"
        )
        #expect(xcodebuild("build", "-scheme", "App", "-destination", "platform=DriverKit") == "xcodebuild build App driverkit")
        #expect(xcodebuild("build", "-scheme", "App", "-sdk", "driverkit") == "xcodebuild build App driverkit")
    }

    @Test func xcodebuildSortsDestinationsAndFilters() {
        let first = xcodebuild(
            "test", "-scheme", "App", "-destination", "platform=macOS", "-destination", "platform=iOS Simulator,id=A",
            "-only-testing:B", "-only-testing", "A"
        )
        let second = xcodebuild(
            "test", "-scheme", "App", "-only-testing:A", "-only-testing:B", "-destination", "platform=iOS Simulator,id=C",
            "-destination", "platform=macOS", "-destination", "platform=iOS Simulator,id=D"
        )
        #expect(first == "xcodebuild test App iphonesimulator,macosx only:A,B")
        #expect(second == first)
    }

    @Test func xcodebuildDestinationWithoutAPlatformAddsNone() {
        #expect(xcodebuild("test", "-scheme", "App", "-destination", "id=AAAA-1111") == "xcodebuild test App")
        #expect(xcodebuild("test", "-scheme", "App", "-destination", "name=iPhone 17") == "xcodebuild test App")
    }

    @Test func xcodebuildWithoutSchemeNamesTargetsElseTheProject() {
        #expect(xcodebuild("-target", "B", "-target", "A") == "xcodebuild build A,B")
        #expect(xcodebuild("-project", "/work/wt-01/App.xcodeproj") == "xcodebuild build App")
        #expect(xcodebuild("-workspace", "/x/Suite.xcworkspace", "archive") == "xcodebuild archive Suite")
        #expect(xcodebuild() == "xcodebuild build")
    }

    @Test func xcodebuildFlagValuesAreNeverActions() {
        #expect(xcodebuild("build", "-scheme", "test") == "xcodebuild build test")
        #expect(xcodebuild("-scheme", "App", "-configuration", "archive") == "xcodebuild build App archive")
    }

    @Test func xcodebuildTrailingFlagWithoutValue() {
        #expect(xcodebuild("build", "-scheme") == "xcodebuild build")
        #expect(xcodebuild("test", "-scheme", "App", "-only-testing") == "xcodebuild test App")
    }

    // MARK: - swift

    @Test func swiftNamesSubcommandPackageConfigurationAndFilter() {
        #expect(swift("build") == "swift build")
        #expect(
            swift("test", "--package-path", "packages/Core", "-c", "release", "--filter", "Config")
                == "swift test Core release filter:Config"
        )
    }

    @Test func swiftIgnoresFlagOrderPathsAndJobs() {
        let first = swift(
            "test", "--filter", "B", "--package-path", "/work/wt-01/packages/Core", "--scratch-path", "/tmp/a", "-j", "4",
            "--filter", "A"
        )
        let second = swift(
            "test", "--configuration=debug", "--filter=A", "--filter=B", "--package-path=packages/Core", "--jobs=9"
        )
        let third = swift("test", "--filter", "A", "--filter", "B", in: "/work/wt-01/packages/Core")
        #expect(first == "swift test Core filter:A,B")
        #expect(second == first)
        #expect(third == first)
    }

    @Test func swiftOmitsTheWorktreeRootsName() {
        #expect(swift("build", "--package-path", ".") == "swift build")
        #expect(swift("build", "--package-path", "/work/wt-01/") == "swift build")
        #expect(swift("build", "--package-path", "..", in: "/work/wt-01/packages") == "swift build")
    }

    @Test func swiftDiffersBySubcommandPackageProductAndPlatform() {
        let labels = [
            swift("build"),
            swift("test"),
            swift("build", "--package-path", "packages/Core"),
            swift("build", "--package-path", "packages/UI"),
            swift("build", "-c", "release"),
            swift("build", "--product", "daemon"),
            swift("build", "--target", "daemon"),
            swift("build", "--build-tests"),
            swift("build", "--triple", "arm64-apple-ios"),
            swift("build", "--swift-sdk", "wasm"),
            swift("test", "--filter", "A"),
            swift("test", "--skip", "A"),
            swift("test", "--skip-build"),
            swift("test", "--enable-code-coverage"),
            swift("test", "--sanitize", "address"),
            swift("test", "--sanitize=thread"),
        ]
        #expect(labels.allSatisfy { $0 != nil })
        #expect(Set(labels).count == labels.count)
    }

    @Test func swiftStopsAtTheSeparator() {
        #expect(swift("test", "--", "--filter", "A", "-c", "release") == "swift test")
    }

    @Test func swiftCompilerArgumentsAreNotItsFlags() {
        #expect(swift("build", "-Xswiftc", "-c", "-Xcc", "--filter", "--product", "daemon") == "swift build product:daemon")
    }

    // MARK: - Directories

    @Test func swiftFromASubdirectoryNamesItsPackage() throws {
        let tree = try Tree("repo/.git/", "repo/packages/Core/Package.swift", "repo/packages/Core/Sources/", "repo/Tests/")
        defer { tree.remove() }
        let root = tree.path("repo")
        func label(_ directory: String) -> String? {
            ShimLabel.make(command: ["swift", "build"], directory: tree.path(directory), root: root)
        }
        #expect(label("repo/packages/Core/Sources") == "swift build Core")
        #expect(label("repo/packages/Core") == "swift build Core")
        // No `Package.swift` up to the root: the directory itself.
        #expect(label("repo/Tests") == "swift build Tests")
        try Data().write(to: URL(fileURLWithPath: root + "/Package.swift"))
        #expect(label("repo/Tests") == "swift build")
    }

    @Test func swiftOmitsAnotherCheckoutsRootName() throws {
        let tree = try Tree("here/.git/", "wt-09/.git/")
        defer { tree.remove() }
        let label = ShimLabel.make(
            command: ["swift", "build", "--package-path", tree.path("wt-09")], directory: tree.path("here"), root: tree.path("here")
        )
        #expect(label == "swift build")
    }

    @Test func xcodebuildImplicitProjectIsNamed() throws {
        let tree = try Tree(
            "repo/.git/", "repo/apps/small/Small.xcodeproj/", "repo/apps/huge/Huge.xcodeproj/", "repo/apps/huge/Suite.xcworkspace/",
            "repo/apps/two/A.xcodeproj/", "repo/apps/two/B.xcodeproj/"
        )
        defer { tree.remove() }
        func label(_ directory: String) -> String? {
            ShimLabel.make(command: ["xcodebuild"], directory: tree.path(directory), root: tree.path("repo"))
        }
        #expect(label("repo/apps/small") == "xcodebuild build Small")
        #expect(label("repo/apps/huge") == "xcodebuild build Suite")
        #expect(label("repo/apps/two") == "xcodebuild build two")
        #expect(label("repo") == "xcodebuild build")
    }

    // MARK: - Both

    @Test func longFilterListsStayShortAndDistinct() throws {
        let names = (0..<40).map { "AppTests/SomeRatherLongSuiteName\($0)" }
        func label(_ names: [String]) -> String? {
            ShimLabel.make(
                command: ["xcodebuild", "test", "-scheme", "App"] + names.map { "-only-testing:\($0)" }, directory: "/w", root: "/w"
            )
        }
        let all = try #require(label(names))
        #expect(all.count <= 120)
        #expect(label(names.reversed()) == all)
        #expect(label(Array(names.dropLast())) != all)
    }

    @Test func otherCommandsHaveNoLabel() {
        #expect(ShimLabel.make(command: ["/bin/sh", "-c", "x"], directory: "/w", root: "/w") == nil)
        #expect(ShimLabel.make(command: [], directory: "/w", root: "/w") == nil)
    }

    @Test func shimRunOptionsCarryTheLabelAndAutoWeight() {
        let options = CLIParse.shimRunOptions(
            command: ["/x/swift", "build"], environment: [:], directory: "/w/pkg", root: "/w"
        )
        #expect(options.label == "swift build pkg")
        #expect(options.autoWeight && options.weight == 1)
    }
}

/// A temporary directory tree: entries ending in `/` are directories, others empty files.
private struct Tree {
    let base = FileManager.default.temporaryDirectory.appending(path: "shim-label-\(UUID().uuidString)")

    init(_ entries: String...) throws {
        for entry in entries {
            let url = base.appending(path: entry)
            let directory = entry.hasSuffix("/") ? url : url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if !entry.hasSuffix("/") { try Data().write(to: url) }
        }
    }

    func path(_ relative: String) -> String { base.appending(path: relative).path }

    func remove() { try? FileManager.default.removeItem(at: base) }
}
