import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `ProjectIdentityDetector`: a project's name and icon from its files (#902).
@Suite(.timeLimit(.minutes(1))) struct ProjectIdentityDetectorTests {
    private func name(_ f: IconFixture) -> DetectedName? { ProjectIdentityDetector().detect(root: f.root).name }

    /// A `project.pbxproj` with one target per entry; `settings` are the Release build settings, in plist syntax.
    private func pbxproj(_ targets: [(name: String, type: String, settings: String)], config: String = "") -> String {
        var objects = ""
        for (index, target) in targets.enumerated() {
            objects += """
            T\(index) /* \(target.name) */ = {isa = PBXNativeTarget; name = "\(target.name)"; productType = "com.apple.product-type.\(target.type)"; buildConfigurationList = L\(index); };
            L\(index) = {isa = XCConfigurationList; buildConfigurations = (D\(index), R\(index), ); };
            D\(index) = {isa = XCBuildConfiguration; name = Debug; buildSettings = { INFOPLIST_KEY_CFBundleDisplayName = "Debug Name"; }; };
            R\(index) = {isa = XCBuildConfiguration; name = Release; \(config) buildSettings = { \(target.settings) LIST = ("$(inherited)", "a b", ); }; };

            """
        }
        return """
        // !$*UTF8*$!
        {
            archiveVersion = 1;
            objects = {
                P = {isa = PBXProject; mainGroup = G; targets = (\(targets.indices.map { "T\($0)" }.joined(separator: ", "))); };
                G = {isa = PBXGroup; children = (C, ); sourceTree = "<group>"; };
                C = {isa = PBXGroup; path = Config; children = (X, ); sourceTree = "<group>"; };
                X = {isa = PBXFileReference; path = App.xcconfig; sourceTree = "<group>"; };
        \(objects)
            };
            rootObject = P /* Project object */;
        }
        """
    }

    private static let displayName = "INFOPLIST_KEY_CFBundleDisplayName"

    // MARK: Folder name

    @Test(arguments: [
        ("my-app", "My App"), ("my_cool--app", "My Cool App"), ("percolator", "Percolator"), ("PetLog", "PetLog"), ("my-iOS-app", "My iOS App"),
        ("example.com", "example.com"), (".dotfiles", ".dotfiles"), ("app2", "App2"), ("2048-game", "2048 Game"), ("élan-vital", "Élan Vital"),
        ("My App", "My App"), ("---", "---"), ("日本語", "日本語")
    ])
    func tidiesAFolderName(folder: String, expected: String) {
        #expect(ProjectIdentityDetector.tidied(folder) == expected)
    }

    @Test func packageNamesAreIgnored() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("package.json", text: #"{"name": "@acme/other"}"#)
        try f.write("Cargo.toml", text: "[package]\nname = \"other\"")
        #expect(name(f) == DetectedName(value: "My App"))
    }

    // MARK: package.json

    @Test func readsProductName() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("package.json", text: #"{"name": "x", "productName": " Goose Alarm ", "build": {"productName": "Other"}}"#)
        #expect(name(f) == DetectedName(value: "Goose Alarm", file: "package.json", key: "productName"))
        try f.write("package.json", text: #"{"productName": 3, "build": {"productName": "Builder"}}"#)
        #expect(name(f) == DetectedName(value: "Builder", file: "package.json", key: "build.productName"))
    }

    // MARK: Xcode

    @Test func readsThePbxprojReleaseNameOfTheFirstApplication() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj([
            ("Widget", "app-extension", "\(Self.displayName) = Widget;"),
            ("Helper", "application", ""),
            ("App", "application", #"\#(Self.displayName) = "Table \"for\" \U0046our";"#)
        ]))
        #expect(name(f) == DetectedName(value: #"Table "for" Four"#, file: "App.xcodeproj", key: Self.displayName))
    }

    @Test func readsInfoPlistAndResolvesVariables() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("ios/App.xcodeproj/project.pbxproj", text: pbxproj([("App", "application", #"INFOPLIST_FILE = "$(SRCROOT)/App/Info.plist"; PRODUCT_NAME = "${TARGET_NAME} & Co";"#)]))
        try f.write("ios/App/Info.plist", text: "<plist><dict><key>CFBundleDisplayName</key>\n\t<string>$(PRODUCT_NAME) &lt;3</string></dict></plist>")
        #expect(name(f) == DetectedName(value: "App & Co <3", file: "ios/App/Info.plist", key: "CFBundleDisplayName"))
    }

    @Test func readsAnXcconfigWithItsIncludes() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj([("App", "application", "")], config: "baseConfigurationReference = X;"))
        try f.write("Config/App.xcconfig", text: """
        #include "../Shared/Base.xcconfig"
        \(Self.displayName) = $(SHOWN) // the name
        """)
        try f.write("Shared/Base.xcconfig", text: "SHOWN[config=Debug] = App Dev\nSHOWN[config=Release] = Real App\nSHOWN[sdk=iphoneos*] = Phone\n#include \"../Config/App.xcconfig\"")
        #expect(name(f) == DetectedName(value: "Real App", file: "Config/App.xcconfig", key: Self.displayName))
        try f.write("Config/App.xcconfig", text: "\(Self.displayName)[config=Release] = Goose [Beta] = 1\nno assignment")
        #expect(name(f)?.value == "Goose [Beta] = 1")
    }

    /// A configuration file in a folder Xcode follows, named by the folder and the path below it.
    @Test func readsAnXcconfigBelowAFollowedFolder() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj(
            [("App", "application", "")], config: "baseConfigurationReferenceAnchor = C; baseConfigurationReferenceRelativePath = Deep/R.xcconfig;"))
        try f.write("Config/Deep/R.xcconfig", text: "\(Self.displayName) = Followed")
        #expect(name(f) == DetectedName(value: "Followed", file: "Config/Deep/R.xcconfig", key: Self.displayName))
    }

    /// The JSON project format, as this repo's: trailing commas, xcconfig per configuration, inline settings.
    @Test func readsTheJSONProject() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func write(_ settings: String) throws {
            try f.write("apps/mac/App.xcodeproj/project.xcproj", text: """
            { "configurations": [ "Debug", "Release", ],
              "build-settings": { "SUFFIX": "Pro" },
              "targets": [
                { "name": "Tests", "product-type": "bundle.unit-test", "build-settings": { "\(Self.displayName)": "Tests" } },
                { "name": "App", "product-type": "application", \(settings)
                  "specialized-configurations": [ { "name": "Debug", "file": "D.xcconfig" }, { "name": "Release", "file": "Config/R.xcconfig" }, ], },
              ], }
            """)
        }
        try f.write("apps/mac/Config/R.xcconfig", text: "\(Self.displayName)[config=Release] = App $(SUFFIX)")
        try write("")
        #expect(name(f) == DetectedName(value: "App Pro", file: "apps/mac/Config/R.xcconfig", key: Self.displayName))
        try write(#""build-settings": { "\#(Self.displayName)": "Inline", "LIST": ["a"] },"#)
        #expect(name(f) == DetectedName(value: "Inline", file: "apps/mac/App.xcodeproj", key: Self.displayName))
    }

    // MARK: Precedence

    @Test func theNearestSourceWinsThenXcode() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("examples/Demo.xcodeproj/project.pbxproj", text: pbxproj([("A", "application", "\(Self.displayName) = Example;")]))
        try f.write("node_modules/x/package.json", text: #"{"productName": "Module"}"#)
        #expect(name(f)?.value == "My App")
        try f.write("apps/desktop/package.json", text: #"{"productName": "Desktop"}"#)
        #expect(name(f)?.value == "Desktop")
        try f.write("apps/phone/App.xcodeproj/project.pbxproj", text: pbxproj([("A", "application", "\(Self.displayName) = Phone;")]))
        #expect(name(f)?.value == "Phone")
        try f.write("package.json", text: #"{"productName": "Root"}"#)
        #expect(name(f)?.value == "Root")
    }

    // MARK: Hostile files

    @Test func unusableNamesFallThrough() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        for raw in ["", "   ", "$(UNKNOWN)", "a\\nb", "...", "\\u202e"] {
            try f.write("package.json", text: #"{"productName": "\#(raw)"}"#)
            #expect(name(f)?.value == "My App", "\(raw)")
        }
        try f.write("package.json", text: "[1")
        #expect(name(f)?.value == "My App")
        try f.write("package.json", text: #"{"productName": "\#(String(repeating: "x", count: 5000))"}"#)
        #expect(name(f)?.value.count == DeviceName.maxLength)
    }

    @Test func settingsThatGoRoundOrGrowEndWithoutAName() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj([("A", "application", #"\#(Self.displayName) = "$(A)"; A = "$(B)$(B)"; B = "$(A)$(A)";"#)]))
        #expect(name(f)?.value == "My App")
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj([("A", "application", #"\#(Self.displayName) = "$(A";"#)]))
        #expect(name(f)?.value == "My App")
    }

    @Test func deepAndBrokenProjectsAreNoName() {
        let deep = String(repeating: "(", count: 2_000_000)
        #expect(OpenStepPlist.parse(Data(deep.utf8)) == nil)
        for broken in ["", "{", "{a", "{a = ", "{a = b", "{a = \"b", "(a", "(a b)", "/* x", "\"\\", "\"\\U12\"", "{a = b;"] {
            #expect(OpenStepPlist.parse(Data(broken.utf8)) == nil, "\(broken)")
        }
        #expect(OpenStepPlist.parse(Data("{a = (b, 'c d', ); /* x */ e = {}; // y\n}".utf8)) == .dictionary([
            "a": .array([.string("b"), .string("c d")]), "e": .dictionary([:])
        ]))
    }

    @Test func groupsThatHoldEachOtherEnd() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        let text = pbxproj([("A", "application", "")], config: "baseConfigurationReference = X;")
            .replacingOccurrences(of: "children = (X, )", with: "children = (G, C, X, )")
        try f.write("App.xcodeproj/project.pbxproj", text: text)
        try f.write("Config/App.xcconfig", text: "\(Self.displayName) = Found")
        #expect(name(f)?.value == "Found")
    }

    @Test func nothingIsReadThroughLinksOrOutsideTheRepo() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        let outside = f.root.deletingLastPathComponent()
        try Data(#"{"productName": "Outside"}"#.utf8).write(to: outside.appending(path: "secret.json"))
        try Data("\(Self.displayName) = Outside".utf8).write(to: outside.appending(path: "secret.xcconfig"))
        try f.link("package.json", to: "../secret.json")
        try f.write("App.xcodeproj/project.xcproj", text: #"{"targets": [{"name": "A", "product-type": "application", "specialized-configurations": [{"name": "Release", "file": "../secret.xcconfig"}]}]}"#)
        #expect(name(f)?.value == "My App")
        try f.link("linked.xcconfig", to: "../secret.xcconfig")
        try f.write("App.xcodeproj/project.xcproj", text: #"{"targets": [{"name": "A", "product-type": "application", "specialized-configurations": [{"name": "Release", "file": "linked.xcconfig"}]}]}"#)
        #expect(name(f)?.value == "My App")
    }

    @Test func oversizedFilesAreSkipped() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        let padding = String(repeating: " ", count: ProjectIdentityDetector.maxPackageBytes)
        try f.write("package.json", text: #"{"productName": "Big"}"# + padding)
        #expect(name(f)?.value == "My App")
    }

    @Test func theSearchStopsAtItsBudget() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("a/b/c/d/package.json", text: #"{"productName": "Deep"}"#)
        #expect(name(f)?.value == "My App")
        try f.write("a/b/c/package.json", text: #"{"productName": "Found"}"#)
        #expect(name(f)?.value == "Found")
        #expect(ProjectIdentityDetector(maxEntries: 2).detect(root: f.root).name?.value == "My App")
    }

    /// The home folder and those above it: named, never searched.
    @Test func homeIsNotSearched() throws {
        let f = try IconFixture(name: "my-home")
        defer { f.remove() }
        try f.write("package.json", text: #"{"productName": "No"}"#)
        try f.write("icon.png", data: IconFixture.png())
        let expected = ProjectDetection(name: DetectedName(value: "My Home"))
        #expect(ProjectIdentityDetector(home: f.root).detect(root: f.root) == expected)
        #expect(ProjectIdentityDetector(home: f.root.appending(path: "me")).detect(root: f.root) == expected)
        #expect(ProjectIdentityDetector(home: f.root.appending(path: "me")).detect(root: URL(fileURLWithPath: "/")).name?.value == "/")
    }

    // MARK: Icon

    @Test func takesTheFindersBestIcon() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        #expect(ProjectIdentityDetector().detect(root: f.root).icon == nil)
        try f.write("logo.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon == DetectedIcon(path: "logo.png", kind: .file))
        try f.write("public/favicon.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon == DetectedIcon(path: "public/favicon.png", kind: .web))
    }

    @Test func iconsOfOtherProjectsAreLeftOut() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        for folder in ["Examples/Demo", "vendor/lib", ".claude/worktrees/x"] { try f.write("\(folder)/AppIcon.appiconset/a.png", data: IconFixture.png()) }
        #expect(ProjectIdentityDetector().detect(root: f.root).icon == nil)
        try f.write(".github/logo.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon?.path == ".github/logo.png")
        // The person's own search still lists them.
        #expect(IconCandidateFinder().find(root: f.root).count == 4)
    }

    @Test func prefersTheReleasedAppsIcon() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("A/AppIcon-Dev.appiconset/a.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon?.path == "A/AppIcon-Dev.appiconset/a.png")
        try f.write("A/AppIcon.appiconset/a.png", data: IconFixture.png())
        try f.write("logo.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon?.path == "A/AppIcon.appiconset/a.png")
    }

    // MARK: The right one (#1735)

    private func icon(_ f: IconFixture, keeping path: String? = nil, _ kind: IconCandidateKind = .file) -> String? {
        let current = path.map { ProjectDetection(icon: DetectedIcon(path: $0, kind: kind)) }
        return ProjectIdentityDetector().detect(root: f.root, keeping: current).icon?.path
    }

    private func writeBundle(_ f: IconFixture, _ path: String) throws {
        try f.writeBundle(path, json: IconComposerRendererTests.layers(#"{ "image-name" : "a.png" }"#), assets: ["a.png": IconFixture.png()])
    }

    @Test func aHelperAppsIconIsNotTheProjects() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("helpers/remote/App/Assets.xcassets/AppIcon.appiconset/a.png", data: IconFixture.png())
        #expect(icon(f) == nil)
        try writeBundle(f, "apple/Goose/AppIcon.icon")
        #expect(icon(f) == "apple/Goose/AppIcon.icon")
        // Not by its folder's name: the nearer app's wins, set or bundle.
        try f.write("apple/Goose/Remote/Assets.xcassets/AppIcon.appiconset/a.png", data: IconFixture.png())
        #expect(icon(f) == "apple/Goose/AppIcon.icon")
        #expect(icon(f, keeping: "apple/Goose/Remote/Assets.xcassets/AppIcon.appiconset/a.png", .xcodeAppIcon) == "apple/Goose/Remote/Assets.xcassets/AppIcon.appiconset/a.png",
                "one in use stays")
    }

    /// Flutter calls the main app's folder and target Runner.
    @Test func aFlutterAppIsTheProjects() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("ios/Runner/Assets.xcassets/AppIcon.appiconset/a.png", data: IconFixture.png())
        try f.write("ios/Runner.xcodeproj/project.pbxproj", text: pbxproj([("Runner", "application", "\(Self.displayName) = Goose;")]))
        #expect(icon(f) == "ios/Runner/Assets.xcassets/AppIcon.appiconset/a.png")
        #expect(name(f)?.value == "Goose")
    }

    @Test func iconsOfOtherThingsAreNotTheProjects() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        for path in ["SocialSDK/Dialog.bundle/images/sdkicon.png", "old_backup_2026-02-10/images/icon.png", "assets/chrome-logo.png", "assets/icon-error.svg", "GooseSample/assets/icon.png"] {
            try f.write(path, data: IconFixture.png())
        }
        #expect(icon(f) == nil)
        #expect(icon(f, keeping: "assets/chrome-logo.png") == nil, "one in use that no longer counts goes")
        try f.write("plugin/assets/icon.png", data: IconFixture.png(width: 200, height: 200))
        #expect(icon(f) == "plugin/assets/icon.png")
        try f.write("docs/logo.png", data: IconFixture.png(width: 90, height: 90))
        #expect(icon(f) == "docs/logo.png", "the project's own before a part's")
        try f.write("plugin/public/favicon.svg", text: "<svg/>")
        #expect(icon(f) == "docs/logo.png", "also before a part's favicon")
    }

    @Test func theLargerIconOfASiteWins() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("index.html", text: #"<link rel="icon" href="/favicon-32x32.png">"#)
        try f.write("static/favicon-32x32.png", data: IconFixture.png(width: 32, height: 32))
        try f.write("public/favicon-32x32.png", data: IconFixture.png(width: 32, height: 32))
        try f.write("static/apple-touch-icon.png", data: IconFixture.png(width: 180, height: 180))
        #expect(icon(f) == "static/apple-touch-icon.png")
        #expect(icon(f, keeping: "static/favicon-32x32.png", .web) == "static/apple-touch-icon.png")
        // By its pixels, not by the number in its name; a wide image by its short side.
        try f.write("static/favicon-999.png", data: IconFixture.png(width: 16, height: 16))
        try f.write("logo.png", data: IconFixture.png(width: 400, height: 100))
        #expect(icon(f) == "static/apple-touch-icon.png")
        try f.write("logo.png", data: IconFixture.png(width: 400, height: 400))
        #expect(icon(f) == "logo.png")
    }

    @Test func aMaskIsNoIcon() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        for mask in ["favicon-mask.svg", "favicon-monochrome.svg"] { try f.write("public/\(mask)", text: "<svg/>") }
        try f.write("index.html", text: #"<link rel="icon" href="/favicon-mask.svg">"#)
        #expect(icon(f) == nil)
        try f.write("public/icon.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon == DetectedIcon(path: "public/icon.png", kind: .web))
        #expect(IconCandidateFinder().find(root: f.root).map(\.path).first == "public/icon.png", "the person's search lists masks last")
        #expect(IconCandidateFinder().find(root: f.root).count == 3)
    }

    @Test func thePrimaryAppIconWins() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        for index in 0..<10 { try f.write("App/Icons.xcassets/Black\(index)Icon.appiconset/a.png", data: IconFixture.png()) }
        #expect(icon(f) == "App/Icons.xcassets/Black0Icon.appiconset/a.png")
        try f.write("App/Parts/Default.xcassets/AppIconLLC.appiconset/a.png", data: IconFixture.png())
        #expect(icon(f) == "App/Parts/Default.xcassets/AppIconLLC.appiconset/a.png")
        try writeBundle(f, "App/Parts/My-App.icon")
        #expect(icon(f) == "App/Parts/My-App.icon", "named like the project; many sets don't hide it")
    }

    @Test func aSampleAppsNameIsNotTheProjects() throws {
        let f = try IconFixture(name: "GooseSDK")
        defer { f.remove() }
        let app = pbxproj([("iOS Sample", "application", "\(Self.displayName) = Sample;"), ("GooseTests", "application", "\(Self.displayName) = Tests;")])
        try f.write("GooseSDKSample/A.xcodeproj/project.pbxproj", text: pbxproj([("App", "application", "\(Self.displayName) = Goose;")]))
        try f.write("sdk/A.xcodeproj/project.pbxproj", text: app)
        try f.write("sdk/GooseDemo.xcodeproj/project.pbxproj", text: pbxproj([("App", "application", "\(Self.displayName) = Goose;")]))
        #expect(name(f) == DetectedName(value: "GooseSDK"))
        // A project that is itself a sample is its own.
        let own = try IconFixture(name: "goose-demo")
        defer { own.remove() }
        try own.write("GooseDemo/GooseDemo.xcodeproj/project.pbxproj", text: pbxproj([("GooseDemo", "application", "\(Self.displayName) = Honk;")]))
        #expect(name(own)?.value == "Honk")
    }

    @Test func theMainTargetNamesTheProject() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func write(_ targets: [(String, String)]) throws {
            try f.write("Goose.xcodeproj/project.pbxproj", text: pbxproj(targets.map { ($0.0, "application", "\(Self.displayName) = \"\($0.1)\";") }))
        }
        try write([("Goose Helper", "Goose Agent"), ("Goose Watch App", "Wrist"), ("Goose Beta", "Goose B"), ("Canary", "Goose Canary"), ("Extra", "Extra"), ("Goose", "Goose Alarm")])
        #expect(name(f)?.value == "Goose Alarm")
        try write([("Goose Helper", "Goose Agent"), ("Goose Beta", "Goose B"), ("Extra", "Extra")])
        #expect(name(f)?.value == "Extra")
        try write([("Other", "Goose Nightly"), ("Goose Helper", "Goose Agent")])
        #expect(name(f)?.value == "Goose Agent", "a released app's name before a development build's")
        try write([("Goose", "Goose Nightly")])
        #expect(name(f)?.value == "Goose Nightly", "the only one")
        try f.write("Goose.xcodeproj/project.pbxproj", text: "{")
        try f.write("apps/beta/package.json", text: #"{"productName": "Goose B"}"#)
        try f.write("apps/desktop/package.json", text: #"{"productName": "Goose"}"#)
        #expect(name(f)?.value == "Goose")
    }

    /// Words that mark other things are fine in the project's own name.
    @Test(arguments: [
        ("speedtest-ios", "SpeedTest", "SpeedTest"), ("client", "SpeedTest", "App"), ("Helper", "Helper/Helper", "Helper"),
        ("mail", "CanaryMail", "App"), ("db-backup", "DBBackup/DBBackup", "DBBackup")
    ])
    func aProjectMayBeNamedLikeAnotherThing(root: String, project: String, folder: String) throws {
        let f = try IconFixture(name: root)
        defer { f.remove() }
        let target = (project as NSString).lastPathComponent
        try f.write("\(project).xcodeproj/project.pbxproj", text: pbxproj([
            ("Mail Helper", "application", "\(Self.displayName) = Helps;"), (target, "application", "\(Self.displayName) = \"Canary Own\";")
        ]))
        try f.write("\(folder)/Assets.xcassets/AppIcon.appiconset/a.png", data: IconFixture.png())
        #expect(icon(f) != nil)
        // "Canary" is a development word unless the project's name has it.
        #expect(name(f)?.value == (root == "mail" ? "Canary Own" : "Helps"))
        #expect(name(f)?.file == "\(project).xcodeproj")
    }

    @Test func aLoneDemoOfTheProjectDoesNotNameIt() throws {
        let f = try IconFixture(name: "goose")
        defer { f.remove() }
        try f.write("GooseDemo.xcodeproj/project.pbxproj", text: pbxproj([("GooseDemo", "application", "\(Self.displayName) = Demo;")]))
        #expect(name(f) == DetectedName(value: "Goose"))
    }

    @Test func aProjectNamedMonoHasItsIcon() throws {
        let f = try IconFixture(name: "mono")
        defer { f.remove() }
        try f.write("assets/mono-logo.png", data: IconFixture.png())
        #expect(icon(f) == "assets/mono-logo.png")
    }

    /// A linked image counts with its real size, and a `favicon` folder isn't a part of the project.
    @Test func linksAndFaviconFoldersCount() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("design/big.png", data: IconFixture.png(width: 200, height: 200))
        try f.write("public/favicon-16.png", data: IconFixture.png(width: 16, height: 16))
        try f.link("public/apple-touch-icon.png", to: "../design/big.png")
        #expect(icon(f) == "public/apple-touch-icon.png")
        try FileManager.default.removeItem(at: f.root.appending(path: "public/apple-touch-icon.png"))
        try f.write("public/favicon/touch.png", data: IconFixture.png(width: 180, height: 180))
        try f.write("index.html", text: #"<link rel="apple-touch-icon" href="/favicon/touch.png">"#)
        try f.write("docs/logo.png", data: IconFixture.png(width: 32, height: 32))
        #expect(icon(f) == "public/favicon/touch.png")
    }

    /// The watcher doesn't know the display name, so detection doesn't pick a file by it.
    @Test func aFileNamedAfterTheDisplayNameIsNoCandidate() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write("package.json", text: #"{"productName": "Goose"}"#)
        try f.write("assets/goose.png", data: IconFixture.png())
        #expect(icon(f) == nil)
        try writeBundle(f, "Alt.icon")
        try writeBundle(f, "Goose.icon")
        #expect(icon(f) == "Goose.icon", "it ranks")
    }

    @Test(arguments: [
        ("Goose (Beta)", "Goose"), ("Goose [Nightly]", "Goose"), ("Goose (Classic)", "Goose (Classic)"), ("Goose Beta", "Goose Beta"),
        ("(Beta)", "(Beta)"), ("Goose ()", "Goose ()"), ("Goose)", "Goose)"), ("Goose (Beta) 2", "Goose (Beta) 2")
    ])
    func dropsTheChannelInBrackets(name: String, expected: String) {
        #expect(ProjectIdentityDetector.withoutChannel(name) == expected)
    }

    @Test func wordsSplitAtCapitalsAndSeparators() {
        #expect(ProjectPathRules.words("MEOAppIcon-dark29@2x") == ["meo", "app", "icon", "dark", "x"])
        #expect(ProjectPathRules.words("GooseSDKSample_v2") == ["goose", "sdk", "sample", "v"])
        #expect(ProjectPathRules.words("2048 --") == [])
    }

    @Test(arguments: [
        ("icon.png", true), ("Icon-72@2x.png", true), ("AppIcon29x29.png", true), ("logo-dark.svg", true), ("MyApp-logo.png", true), ("my-app.png", true),
        ("icon-dev.png", true), ("icon-iOS.png", true), ("AppIcon-macOS.png", true), ("my-app-banner.png", false), ("chrome-logo.png", false), ("command-icon.png", false), ("sdkicon.png", false), ("dark.png", false)
    ])
    func plainIconNames(file: String, isPlain: Bool) {
        #expect(ProjectPathRules(projectNames: ["my-app"]).isPlainIconName("assets/\(file)") == isPlain)
    }

    // MARK: Following (#1729)

    /// One more file in the repo doesn't take over from the icon in use; a better kind or the file going does.
    @Test func theIconInUseStaysAmongEquals() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func icon(_ current: DetectedIcon?) -> DetectedIcon? { ProjectIdentityDetector().detect(root: f.root, keeping: ProjectDetection(icon: current)).icon }
        let logo = try f.write("logo.png", data: IconFixture.png())
        let used = try #require(icon(nil))
        try f.write("icon.png", data: IconFixture.png())
        #expect(icon(nil)?.path == "icon.png")
        #expect(icon(used) == used)
        try FileManager.default.removeItem(at: logo)
        #expect(icon(used)?.path == "icon.png")
        try f.write("public/favicon.png", data: IconFixture.png())
        #expect(icon(DetectedIcon(path: "icon.png", kind: .file)) == DetectedIcon(path: "public/favicon.png", kind: .web))
    }

    /// Of an asset catalog the set in use stays, with the image it names now; a development build's gives way.
    @Test func theAppIconSetInUseStays() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func icon(_ current: String) -> String? {
            ProjectIdentityDetector().detect(root: f.root, keeping: ProjectDetection(icon: DetectedIcon(path: current, kind: .xcodeAppIcon))).icon?.path
        }
        func set(_ name: String, image: String) throws {
            try f.write("\(name).appiconset/Contents.json", text: #"{"images":[{"filename":"\#(image)","size":"1024x1024"}]}"#)
            try f.write("\(name).appiconset/\(image)", data: IconFixture.png())
        }
        try set("AppIcon", image: "a.png")
        try set("AppIcon-Blue", image: "b.png")
        try set("AppIcon-Beta", image: "c.png")
        #expect(icon("AppIcon.appiconset/a.png") == "AppIcon.appiconset/a.png")
        #expect(icon("AppIcon-Blue.appiconset/b.png") == "AppIcon-Blue.appiconset/b.png")
        #expect(icon("AppIcon-Beta.appiconset/c.png") == "AppIcon.appiconset/a.png")
        try set("AppIcon", image: "new.png")
        #expect(icon("AppIcon.appiconset/a.png") == "AppIcon.appiconset/new.png")
    }

    /// A submodule is the project's; a linked worktree is a branch's.
    @Test func linkedWorktreesAreSkipped() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write(".git/HEAD", text: "ref: refs/heads/main")
        try f.write("sub/package.json", text: #"{"productName": "Sub"}"#)
        try f.write("sub/.git", text: "gitdir: /x/my-app/.git/worktrees/sub\n")
        try f.write("sub/public/favicon.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root) == ProjectDetection(name: DetectedName(value: "My App")))
        for directory in ["../.git/modules/sub", "../.git/modules/worktrees/sub", "/x/.git/worktrees/wt/modules/sub"] {
            try f.write("sub/.git", text: "gitdir: \(directory)\n")
            let found = ProjectIdentityDetector().detect(root: f.root)
            #expect(found.name?.value == "Sub", "\(directory)")
            #expect(found.icon?.path == "sub/public/favicon.png", "\(directory)")
        }
    }

    /// #1727: a folder holding repositories, added as one project, goes by its own name and files.
    @Test func repositoriesInAPlainFolderDontNameIt() throws {
        let f = try IconFixture(name: "my-shop")
        defer { f.remove() }
        for (repo, name) in [("api", "Shop API"), ("group/web", "Shop Web")] {
            try f.write("\(repo)/.git/HEAD", text: "ref: refs/heads/main")
            try f.write("\(repo)/package.json", text: #"{"productName": "\#(name)"}"#)
            try f.write("\(repo)/public/favicon.png", data: IconFixture.png())
        }
        #expect(ProjectIdentityDetector().detect(root: f.root) == ProjectDetection(name: DetectedName(value: "My Shop")))
        // What an earlier version took from one of them goes too.
        let used = ProjectDetection(
            name: DetectedName(value: "Shop API", file: "api/package.json", key: "productName"), icon: DetectedIcon(path: "api/public/favicon.png", kind: .file))
        #expect(ProjectIdentityDetector().detect(root: f.root, keeping: used) == ProjectDetection(name: DetectedName(value: "My Shop")))
        try f.write("tray/public/favicon.png", data: IconFixture.png())
        #expect(ProjectIdentityDetector().detect(root: f.root).icon?.path == "tray/public/favicon.png", "the folder's own files count")
    }

    /// An icon the search leaves out by now isn't kept, nor is a bundle that no longer renders.
    @Test func anIconThatNoLongerQualifiesGoes() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func icon(_ path: String, _ kind: IconCandidateKind) -> String? {
            ProjectIdentityDetector().detect(root: f.root, keeping: ProjectDetection(icon: DetectedIcon(path: path, kind: kind))).icon?.path
        }
        try f.write("icon.png", data: IconFixture.png())
        try f.write("wt/assets/logo.png", data: IconFixture.png())
        #expect(icon("wt/assets/logo.png", .file) == "wt/assets/logo.png")
        try f.write("wt/.git", text: "gitdir: /x/.git/worktrees/wt\n")
        #expect(icon("wt/assets/logo.png", .file) == "icon.png")
        let layers = IconComposerRendererTests.layers(#"{ "image-name" : "a.png" }"#)
        try f.writeBundle("A.icon", json: layers, assets: ["a.png": IconFixture.png()])
        try f.writeBundle("B.icon", json: layers, assets: ["a.png": IconFixture.png()])
        #expect(icon("B.icon", .iconComposer) == "B.icon")
        try f.write("B.icon/icon.json", text: "{")
        #expect(icon("B.icon", .iconComposer) == "A.icon")
    }

    /// A file being edited or holding conflict markers doesn't take the name away; one without a name does.
    @Test func aBrokenSourceKeepsTheName() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        func keeps(_ name: DetectedName) -> Bool { ProjectIdentityDetector().detect(root: f.root, keeping: ProjectDetection(name: name)).name == name }
        let package = DetectedName(value: "Goose Alarm", file: "package.json", key: "productName")
        try f.write("package.json", text: #"{"productName": "Goose Alarm""#)
        #expect(keeps(package))
        #expect(!keeps(DetectedName(value: "Mine")), "a folder's name has no file to be broken")
        try f.write("package.json", text: "{}")
        #expect(!keeps(package))
        try FileManager.default.removeItem(at: f.root.appending(path: "package.json"))
        #expect(!keeps(package))

        let project = DetectedName(value: "Goose Alarm", file: "App.xcodeproj", key: Self.displayName)
        let plist = DetectedName(value: "Goose Alarm", file: "App/Info.plist", key: "CFBundleDisplayName")
        try f.write("App.xcodeproj/project.pbxproj", text: "{\n<<<<<<< HEAD\n")
        #expect(keeps(project) && keeps(plist))
        try f.write("App.xcodeproj/project.pbxproj", text: pbxproj([("App", "application", "")]))
        #expect(!keeps(project) && !keeps(plist))
        try f.write("App/Info.plist", text: "<plist>\n<<<<<<< HEAD\n")
        #expect(keeps(plist))
        try f.write("App.xcodeproj/project.xcproj", text: "{")
        #expect(keeps(project))
    }

    /// A submodule's or linked worktree's `.git` is a file.
    @Test func aStoppedMergeIsSeenInTheRealGitDirectory() throws {
        let f = try IconFixture(name: "my-app")
        defer { f.remove() }
        try f.write(".git", text: "gitdir: ../real\n")
        #expect(!ProjectIdentityDetector.isMidGitOperation(f.root))
        try f.write("../real/MERGE_HEAD", text: "")
        #expect(ProjectIdentityDetector.isMidGitOperation(f.root))
    }

    @Test(arguments: [
        ("package.json", true), ("apps/mac/package.json", true), ("App.xcodeproj/project.pbxproj", true), ("App.xcodeproj", true),
        ("Config/App.xcconfig", true), ("App/Info.plist", true), ("index.html", true), ("public/favicon.svg", true), ("docs/logo.png", true),
        ("my-app.png", true), ("brand.svg", true), ("public/img/brand.jpg", true), ("A.xcassets/AppIcon.appiconset/64.png", true), ("A.xcassets/AppIcon.appiconset/Contents.json", true),
        ("A.icon/icon.json", true), ("A.icon", true), ("res/mipmap-xhdpi/x.png", true), (".git/logs/HEAD", true), (".git/HEAD", true),
        ("README.md", false), ("Sources/App.swift", false), ("shots/one.png", false), ("data/Contents.json", false),
        ("static/icon.png", true), ("helpers/x/package.json", false), ("old_backup/public/icon.png", false), ("AcmeSample/package.json", false), ("my-app/package.json", true),
        ("node_modules/a/package.json", false), (".build/x/Info.plist", false), (".claude/worktrees/a/package.json", false),
        (".git/worktrees/a/logs/HEAD", false), (".git/index", false), ("", false)
    ])
    func sources(path: String, counts: Bool) {
        #expect(ProjectIdentityDetector.isSource("/x/my-app/\(path)", root: "/x/my-app") == counts)
        #expect(!ProjectIdentityDetector.isSource("/x/my-app-two/\(path)", root: "/x/my-app"))
    }
}
