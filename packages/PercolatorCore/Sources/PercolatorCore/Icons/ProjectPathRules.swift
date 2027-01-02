import Foundation

/// What the names of files, folders and app targets say about whose icon or name they hold (#1735): the project's own
/// app, a development build, or something else. Names only, nothing is read.
struct ProjectPathRules {
    /// Folders (lowercased) whose apps and images aren't the project's own.
    static let foreignFolders: Set<String> = [
        "node_modules", "pods", "carthage", "deriveddata", "build", "dist", "out", "target", "vendor", "third_party", "thirdparty", "external",
        "template", "templates", "fixtures"
    ]
    /// The same, unless the project itself is named so (`Helper/Helper.xcodeproj`).
    static let sideFolders: Set<String> = ["helper", "helpers", "tool", "tools", "script", "scripts"]
    /// A folder, target or Xcode project whose last word is one of these (`FooSDKSample`, `ui-tests`) shows or tests the real one.
    static let sampleWords: Set<String> = ["example", "examples", "sample", "samples", "demo", "demos", "test", "tests"]
    static let backupWords: Set<String> = ["backup", "backups"]
    /// Words that mark a build that isn't the released app.
    static let developmentWords: Set<String> = ["dev", "debug", "beta", "alpha", "staging", "nightly", "development", "rc", "canary", "preview"]
    /// Words of a target that accompanies the main app.
    static let secondaryWords: Set<String> = ["helper", "launcher", "updater", "installer", "uninstaller", "watch", "widget", "widgets", "clip"]
    /// Words of an image drawn in one color, to be tinted.
    static let maskWords: Set<String> = ["mask", "pinned", "mono", "monochrome"]
    /// Folders (lowercased) that only group files: an image in one belongs to whatever holds the folder.
    static let groupingFolders: Set<String> = [
        "resources", "resource", "res", "assets", "asset", "images", "image", "img", "icons", "icon", "logos", "logo", "brand", "branding",
        "art", "artwork", "design", "media", "static", "public", "docs", "doc", ".github", "favicon", "favicons", "src", "source", "sources", "app", "main"
    ]
    static let iconWords: Set<String> = ["icon", "icons", "logo", "logos", "appicon", "applogo", "favicon"]
    /// Words an icon's file name may have besides; digits never count (`icon-512x512@2x`).
    static let describingWords: Set<String> = [
        "app", "x", "px", "light", "dark", "color", "colour", "full", "square", "round", "rounded", "main", "primary", "default", "large", "small", "ios", "macos"
    ]

    /// The project's names (its folder's, its detected one), each as one key.
    private let projectKeys: Set<String>
    private let projectWords: Set<String>
    /// Development words that are the app's own (`CanaryMail`). Not a name's last word: `goose-beta` is a checkout.
    private let ownDevelopmentWords: Set<String>
    private let projectNames: [String]

    init(projectNames: [String]) {
        self.projectNames = projectNames
        projectKeys = Set(projectNames.map(Self.key).filter { !$0.isEmpty })
        let names = projectNames.map(Self.words)
        projectWords = Set(names.joined())
        ownDevelopmentWords = Set(names.flatMap { $0.count > 1 ? $0.dropLast() : $0[...] }).intersection(Self.developmentWords)
    }

    /// With one more name the project goes by.
    func adding(_ name: String) -> ProjectPathRules { ProjectPathRules(projectNames: projectNames + [name]) }

    /// `MEOAppIcon-dark29@2x` -> `meo app icon dark x`: lowercased, split at capitals and at anything but letters.
    static func words(_ name: String) -> [String] {
        var words: [String] = []
        // Apple's spelling is one word.
        let name = name.replacingOccurrences(of: "macOS", with: "Macos").replacingOccurrences(of: "iOS", with: "Ios")
        for part in name.split(whereSeparator: { !$0.isLetter }) {
            let letters = Array(part)
            var start = 0
            for index in letters.indices.dropFirst() where letters[index].isUppercase {
                // `myApp` before the A; `SDKSample` before the S of `Sample`.
                guard !letters[index - 1].isUppercase || (index + 1 < letters.count && letters[index + 1].isLowercase) else { continue }
                words.append(String(letters[start..<index]).lowercased())
                start = index
            }
            words.append(String(letters[start...]).lowercased())
        }
        return words
    }

    private static func key(_ name: String) -> String { words(name).joined() }

    private static func stem(_ path: String) -> String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }

    /// The name is the project's own, whatever its case and separators.
    func isProject(_ name: String) -> Bool { projectKeys.contains(Self.key(name)) }

    /// The project's name, or its first words (`SpeedTest` of `speedtest-ios`); one word alone (`test`) says too little.
    private func isOwn(_ name: String) -> Bool {
        let words = Self.words(name), key = words.joined()
        return projectKeys.contains(key) || words.count > 1 && projectKeys.contains { $0.hasPrefix(key) }
    }

    // MARK: Folders and targets

    /// The folder holds dependencies, helpers, examples, tests, copies, build output or (hidden) a tool's files, not the
    /// project's own app. One named like the project is its own (`load-test/LoadTest`).
    func isForeign(_ folder: String) -> Bool {
        if folder.hasPrefix(".") { return folder != ".github" }
        let name = folder.lowercased(), words = Self.words(folder)
        if Self.foreignFolders.contains(name) { return true }
        return !isOwn(folder) && (Self.sideFolders.contains(name) || Self.isSample(words) || words.contains(where: Self.backupWords.contains))
    }

    /// An application target or Xcode project that shows or tests the real one.
    func isSample(_ name: String) -> Bool { !isOwn(name) && Self.isSample(Self.words(name)) }

    private static func isSample(_ words: [String]) -> Bool { words.last.map(sampleWords.contains) ?? false }

    /// The project's name and more: `GooseDemo` in `goose` is about the project, `SpeedTest` in `client` may be it.
    func extendsProjectName(_ name: String) -> Bool {
        let key = Self.key(name)
        return projectKeys.contains { key.hasPrefix($0) }
    }

    func isDevelopment(_ name: String) -> Bool {
        Self.words(name).contains { Self.developmentWords.contains($0) && !ownDevelopmentWords.contains($0) }
    }

    static func isSecondary(_ name: String) -> Bool { words(name).contains(where: secondaryWords.contains) }

    // MARK: Icons

    func isMask(_ path: String) -> Bool { Self.words(Self.stem(path)).contains { Self.maskWords.contains($0) && !projectWords.contains($0) } }

    /// How much the name of an app icon (`*.appiconset`, `*.icon`) says it is the primary one: `AppIcon` or the project's
    /// name, then one with `AppIcon` in it, then any other (an alternate: `BlackIcon`). Less is better.
    func appIconRank(_ path: String) -> Int {
        let name = Self.stem(path), key = Self.key(name)
        if key == "appicon" || isProject(name) { return 0 }
        return key.contains("appicon") ? 1 : 2
    }

    /// Folders on the way to the icon at `path` that are a part of the project, not only a place for files: 0 is the
    /// project's own (`docs/logo.png`), 1 a part's (`mobile/assets/icon.png`).
    func partDepth(_ path: String) -> Int {
        path.split(separator: "/").dropLast().count { folder in
            let name = folder.lowercased()
            return !Self.groupingFolders.contains(name) && !name.hasSuffix(".xcassets") && !name.hasSuffix(".appiconset")
                && !name.hasPrefix("mipmap-") && !isProject(String(folder))
        }
    }

    /// The image's name says nothing but icon or logo, or starts with the project's name: `app-icon-512.png`, not
    /// `chrome-logo.png`.
    func isPlainIconName(_ path: String) -> Bool {
        let words = Self.words(Self.stem(path))
        var joined = ""
        for (index, word) in words.enumerated() {
            joined += word
            if projectKeys.contains(joined), Self.areDescribing(words[(index + 1)...]) { return true }
        }
        return words.contains(where: Self.iconWords.contains) && Self.areDescribing(words[...])
    }

    private static func areDescribing(_ words: ArraySlice<String>) -> Bool {
        words.allSatisfy { iconWords.contains($0) || describingWords.contains($0) || developmentWords.contains($0) }
    }
}
