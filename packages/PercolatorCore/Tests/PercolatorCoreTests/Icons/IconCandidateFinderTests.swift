import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `IconCandidateFinder`: every image in a repo that could be its icon, ranked (#133).
@Suite(.timeLimit(.minutes(1))) struct IconCandidateFinderTests {
    private func find(_ f: IconFixture, _ finder: IconCandidateFinder = IconCandidateFinder()) -> [String] {
        finder.find(root: f.root).map(\.path)
    }

    private func bundle(_ f: IconFixture, _ path: String, asset: String = "a.png") throws {
        try f.writeBundle(path, json: IconComposerRendererTests.layers(#"{ "image-name" : "\#(asset)" }"#), assets: [asset: IconFixture.png()])
    }

    /// This repo: Icon Composer bundles in `resources/`, brand PNGs/SVGs named after the repo in `resources/brand/`.
    @Test func thePercolatorLayout() throws {
        let f = try IconFixture(name: "percolator")
        defer { f.remove() }
        let png = IconFixture.png()
        try f.writeBundle("resources/Percolator.icon", json: IconComposerRendererTests.percolatorJSON, assets: [
            "Percolator-p-glossy.png": png, "Percolator-background.png": IconFixture.png(width: 32, height: 32, color: (0, 0, 255, 255))
        ])
        try f.writeBundle("resources/Percolator-dev.icon", json: IconComposerRendererTests.percolatorJSON, assets: [
            "Percolator-p-glossy.png": png, "Percolator-background.png": png
        ])
        try f.write("resources/brand/Percolator-1024.png", data: png)
        try f.write("resources/brand/Percolator-2048.png", data: png)
        try f.write("resources/brand/Percolator-4096.png", bytes: ConfigLoader.maxIconImageBytes + 1)
        try f.write("resources/brand/Percolator.svg", text: "<svg/>")
        try f.write("resources/brand/Percolator.afdesign")
        try f.write("resources/brand/background.png", data: png)
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.path) == [
            "resources/Percolator.icon", "resources/Percolator-dev.icon",
            "resources/brand/Percolator.svg", "resources/brand/Percolator-1024.png", "resources/brand/Percolator-2048.png"
        ])
        #expect(found.map(\.kind) == [.iconComposer, .iconComposer, .file, .file, .file])
        let attributes = try FileManager.default.attributesOfItem(atPath: f.root.appending(path: "resources/brand/Percolator-1024.png").path)
        let millis = Int64((try #require(attributes[.modificationDate] as? Date).timeIntervalSince1970 * 1000).rounded(.down))
        #expect(found[3].token == "resources/brand/Percolator-1024.png:\(millis):\(png.count)")
        #expect(found[1].token.hasPrefix("resources/Percolator-dev.icon:"))
    }

    /// snout: an Icon Composer bundle and a website's favicons.
    @Test func theSnoutLayout() throws {
        let f = try IconFixture(name: "snout")
        defer { f.remove() }
        try f.writeBundle("resources/AppIcon-dog.icon", json: IconComposerRendererTests.snoutJSON, assets: ["icon.png": IconFixture.png()])
        try f.write("website/public/favicon-180.png", data: IconFixture.png())
        try f.write("website/public/favicon-512.png", data: IconFixture.png())
        try f.write("website/public/robots.txt")
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.path) == ["resources/AppIcon-dog.icon", "website/public/favicon-512.png", "website/public/favicon-180.png"])
        #expect(found.map(\.kind) == [.iconComposer, .web, .web])
    }

    @Test func xcodeAppIconSetsGiveTheirLargestPNG() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let contents = #"{"images": [{"filename": "small.png", "size": "16x16", "scale": "1x"}, {"filename": "big.png", "size": "512x512", "scale": "2x"}, {"filename": "mid.png", "size": "512x512", "scale": "1x"}]}"#
        try f.write("App/Assets.xcassets/AppIcon.appiconset/Contents.json", text: contents)
        for name in ["small.png", "big.png", "mid.png"] { try f.write("App/Assets.xcassets/AppIcon.appiconset/\(name)") }
        // No usable Contents.json: the largest PNG file.
        try f.write("Other/Assets.xcassets/AppIcon-Dev.appiconset/Contents.json", text: "{")
        try f.write("Other/Assets.xcassets/AppIcon-Dev.appiconset/a.png", bytes: 10)
        try f.write("Other/Assets.xcassets/AppIcon-Dev.appiconset/b.png", bytes: 99)
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.path) == ["App/Assets.xcassets/AppIcon.appiconset/big.png", "Other/Assets.xcassets/AppIcon-Dev.appiconset/b.png"])
        #expect(found.allSatisfy { $0.kind == .xcodeAppIcon })
    }

    @Test func androidGivesTheBestDensityPerResourceFolder() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.write("app/src/main/res/mipmap-hdpi/ic_launcher.png")
        try f.write("app/src/main/res/mipmap-xxxhdpi/ic_launcher.png")
        try f.write("wear/src/main/res/mipmap-mdpi/ic_launcher.png")
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.path) == ["app/src/main/res/mipmap-xxxhdpi/ic_launcher.png", "wear/src/main/res/mipmap-mdpi/ic_launcher.png"])
        #expect(found.allSatisfy { $0.kind == .android })
    }

    @Test func theLargerThenTheLinkedComeFirstAmongWebCandidates() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.write("public/index.html", text: """
        <link rel="stylesheet" href="/x.css"><link rel="apple-touch-icon" href="touch.png?v=2">
        <link href='/img/fav.svg' rel='shortcut icon'><link rel="icon" href="https://cdn.example/x.png"><link rel="icon" href="../../etc/x.png">
        """)
        try f.write("public/touch.png")
        try f.write("public/img/fav.svg", text: "<svg/>")
        try f.write("static/favicon.png")
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.path) == ["public/img/fav.svg", "public/touch.png", "static/favicon.png"])
        #expect(found.allSatisfy { $0.kind == .web })
    }

    @Test func kindsAreRankedAndFilesMatchByName() throws {
        let f = try IconFixture(name: "acme")
        defer { f.remove() }
        try f.write("docs/logo.svg", text: "<svg/>")
        try f.write("icon.png")
        try f.write(".github/acme-banner.png")
        try f.write("assets/images/AppLogo.PNG")
        try f.write("src/logo.png")
        try f.write("public/favicon.svg", text: "<svg/>")
        try f.write("res/mipmap-xhdpi/ic_launcher.png")
        try bundle(f, "Design/App.icon")
        try f.write("AppIcon.appiconset/i.png")
        let found = IconCandidateFinder().find(root: f.root)
        #expect(found.map(\.kind) == [.xcodeAppIcon, .iconComposer, .android, .web, .file, .file, .file, .file])
        #expect(found.suffix(4).map(\.path) == ["docs/logo.svg", ".github/acme-banner.png", "assets/images/AppLogo.PNG", "icon.png"])
    }

    @Test func theSameFileIsListedOnce() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.write("public/index.html", text: #"<link rel="icon" href="/favicon.png">"#)
        try f.write("public/favicon.png")
        try f.write("assets/logo.png")
        try f.link("logo.png", to: "assets/logo.png")
        #expect(find(f) == ["public/favicon.png", "assets/logo.png"])
    }

    @Test func atMostTwentyFour() throws {
        let f = try IconFixture()
        defer { f.remove() }
        for index in 10..<40 { try f.write("icon-\(index).png") }
        let found = find(f)
        #expect(found.count == 24)
        #expect(found.first == "icon-10.png")
    }

    @Test func linkedIndexHTMLAndContentsJSONAreNotRead() throws {
        let f = try IconFixture()
        let outside = try IconFixture()
        defer {
            f.remove()
            outside.remove()
        }
        try outside.write("index.html", text: #"<link rel="icon" href="/favicon.png">"#)
        try outside.write("Contents.json", text: #"{"images":[{"filename":"big.png","size":"1024x1024","scale":"1x"}]}"#)
        try f.write("public/favicon.png")
        try f.write("App.xcassets/AppIcon.appiconset/small.png", bytes: 8)
        try f.write("App.xcassets/AppIcon.appiconset/big.png", bytes: 4)
        try f.link("index.html", to: outside.root.appending(path: "index.html").path)
        try f.link("App.xcassets/AppIcon.appiconset/Contents.json", to: outside.root.appending(path: "Contents.json").path)
        // Neither link is followed: no web reference, and the set falls back to its largest file.
        #expect(find(f) == ["App.xcassets/AppIcon.appiconset/small.png", "public/favicon.png"])
    }

    @Test func aFIFONamedIndexHTMLDoesNotBlock() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.write("public/favicon.png")
        #expect(mkfifo(f.root.appending(path: "index.html").path, 0o644) == 0)
        #expect(find(f) == ["public/favicon.png"])
    }

    @Test func skippedFoldersSymlinksAndBadFilesAreLeftOut() throws {
        let f = try IconFixture()
        let outside = try IconFixture()
        defer {
            f.remove()
            outside.remove()
        }
        for dir in ["node_modules/x", ".build", "Pods/y", "DerivedData", ".git"] {
            try f.write("\(dir)/AppIcon.appiconset/i.png")
            try f.write("\(dir)/assets/logo.png")
        }
        try outside.write("AppIcon.appiconset/i.png")
        try outside.write("logo.png")
        try bundle(outside, "Out.icon")
        try f.link("linked", to: outside.root.path)
        try f.link("assets", to: outside.root.path)
        try f.link("Linked.icon", to: outside.root.appending(path: "Out.icon").path)
        try f.link("logo.png", to: outside.root.appending(path: "logo.png").path)
        try f.write("docs/logo.png", bytes: ConfigLoader.maxIconImageBytes + 1)
        try f.write("docs/icon.gif")
        try f.write("docs/icon.txt")
        try f.write("Bad.icon/icon.json", text: "{")
        try f.write("Empty.icon/README", text: "x")
        try f.write("a/b/c/d/Deep.icon/icon.json", text: IconComposerRendererTests.layers(#"{ "image-name" : "a.png" }"#))
        try f.write("a/b/c/d/Deep.icon/Assets/a.png", data: IconFixture.png())
        // Generic names deeper than three folders.
        try f.write("a/b/c/assets/logo.png")
        #expect(find(f) == [])
    }

    @Test func iconBundlesUpToDepthFour() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try bundle(f, "a/b/c/Deep.icon")
        #expect(find(f) == ["a/b/c/Deep.icon"])
    }

    @Test func theEntryBudgetBoundsTheScan() throws {
        let f = try IconFixture()
        defer { f.remove() }
        for index in 0..<20 { try f.write("aa/file\(index).txt") }
        try f.write("zz/AppIcon.appiconset/i.png")
        #expect(find(f, IconCandidateFinder(maxEntries: 10)) == [])
        #expect(find(f, IconCandidateFinder(maxEntries: 100)) == ["zz/AppIcon.appiconset/i.png"])
    }

    @Test func anEmptyOrMissingRootFindsNothing() throws {
        let f = try IconFixture()
        defer { f.remove() }
        #expect(find(f) == [])
        #expect(IconCandidateFinder().find(root: f.root.appending(path: "gone")).isEmpty)
    }
}
