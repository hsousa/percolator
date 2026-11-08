import Foundation
import Testing
@testable import PercolatorCore

/// `IconComposerRenderer`: an Icon Composer `.icon` bundle to a 1024 px PNG (#133).
@Suite(.timeLimit(.minutes(1))) struct IconComposerRendererTests {
    /// `resources/Percolator.icon/icon.json` of this repo.
    static let percolatorJSON = """
    {
      "fill" : { "automatic-gradient" : "extended-srgb:0.00000,0.53333,1.00000,1.00000" },
      "groups" : [
        {
          "layers" : [
            { "glass" : false, "image-name" : "Percolator-p-glossy.png", "name" : "Percolator-p-glossy" },
            { "glass" : false, "image-name" : "Percolator-background.png", "name" : "Percolator-background" }
          ],
          "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
          "translucency" : { "enabled" : true, "value" : 0.5 }
        }
      ],
      "supported-platforms" : { "circles" : [ "watchOS" ], "squares" : "shared" }
    }
    """

    /// snout's `resources/AppIcon-dog.icon/icon.json`.
    static let snoutJSON = """
    {
      "fill" : { "automatic-gradient" : "display-p3:0.19608,0.42353,0.42745,1.00000" },
      "groups" : [
        {
          "layers" : [ { "glass" : false, "image-name" : "icon.png", "name" : "icon" } ],
          "shadow" : { "kind" : "neutral", "opacity" : 0.5 },
          "translucency" : { "enabled" : true, "value" : 0.5 }
        }
      ],
      "supported-platforms" : { "circles" : [ "watchOS" ], "squares" : "shared" }
    }
    """

    static func layers(_ layers: String, fill: String = #""fill" : "none","#) -> String {
        #"{ \#(fill) "groups" : [ { "layers" : [ \#(layers) ] } ] }"#
    }

    func render(_ f: IconFixture, _ path: String) -> RenderedIcon? {
        if case .success(let rendered) = IconComposerRenderer().render(path, repositoryRoot: f.root) { return rendered }
        return nil
    }

    @Test func rendersThePercolatorShapeFirstLayerOnTop() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.writeBundle("resources/Percolator.icon", json: Self.percolatorJSON, assets: [
            "Percolator-p-glossy.png": IconFixture.png(width: 64, height: 64, color: (255, 0, 0, 255)),
            "Percolator-background.png": IconFixture.png(width: 256, height: 256, color: (0, 255, 0, 255))
        ])
        let rendered = try #require(render(f, "resources/Percolator.icon"))
        #expect(rendered.png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(IconFixture.size(of: rendered.png)?.width == 1024)
        #expect(IconFixture.size(of: rendered.png)?.height == 1024)
        #expect(rendered.png.count <= ConfigLoader.maxIconImageBytes)
        // Top layer (first listed) at the center, the background around it, the fill in the corner.
        #expect(IconFixture.pixel(of: rendered.png, x: 512, y: 512) == [255, 0, 0, 255])
        #expect(IconFixture.pixel(of: rendered.png, x: 512 + 100, y: 512) == [0, 255, 0, 255])
        let corner = try #require(IconFixture.pixel(of: rendered.png, x: 2, y: 1000))
        #expect(corner[3] == 255)
        #expect(corner[2] > 200 && corner[0] < 40)
        #expect(rendered.token.hasPrefix("resources/Percolator.icon:"))
    }

    @Test func rendersTheSnoutShapeWithADisplayP3Fill() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.writeBundle("resources/AppIcon-dog.icon", json: Self.snoutJSON, assets: ["icon.png": IconFixture.png(width: 16, height: 16)])
        let rendered = try #require(render(f, "resources/AppIcon-dog.icon"))
        let corner = try #require(IconFixture.pixel(of: rendered.png, x: 0, y: 1023))
        #expect(corner[3] == 255)
        #expect(corner[1] > corner[0])
    }

    @Test func positionScalesAndTranslatesAndOpacityApplies() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let json = Self.layers("""
        { "image-name" : "a.png", "position" : { "scale" : 2, "translation-in-points" : [ 200, -100 ] }, "opacity" : 0.5 },
        { "image-name" : "b.png", "hidden" : true }
        """)
        try f.writeBundle("x.icon", json: json, assets: [
            "a.png": IconFixture.png(width: 50, height: 50, color: (255, 255, 255, 255)),
            "b.png": IconFixture.png(width: 1024, height: 1024)
        ])
        let rendered = try #require(render(f, "x.icon"))
        // 100x100 centered at (712, 412), half opaque; nothing else (hidden layer, no fill).
        let inside = try #require(IconFixture.pixel(of: rendered.png, x: 750, y: 440))
        #expect((120...135).contains(inside[3]))
        #expect(IconFixture.pixel(of: rendered.png, x: 512, y: 512) == [0, 0, 0, 0])
        #expect(IconFixture.pixel(of: rendered.png, x: 712 + 60, y: 412) == [0, 0, 0, 0])
    }

    @Test func aSolidFillAndAnUnknownColorSpace() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let layer = #"{ "image-name" : "a.png" }"#
        try f.writeBundle("solid.icon", json: Self.layers(layer, fill: #""fill" : { "solid" : "srgb:1.00000,0.00000,0.00000,1.00000" },"#),
                          assets: ["a.png": IconFixture.png(width: 4, height: 4)])
        try f.writeBundle("odd.icon", json: Self.layers(layer, fill: #""fill" : { "solid" : "lab:1,2,3,1" },"#),
                          assets: ["a.png": IconFixture.png(width: 4, height: 4)])
        let solid = try #require(render(f, "solid.icon"))
        #expect(IconFixture.pixel(of: solid.png, x: 0, y: 0) == [255, 0, 0, 255])
        // Unknown color: transparent fill, the layer still renders.
        let odd = try #require(render(f, "odd.icon"))
        #expect(IconFixture.pixel(of: odd.png, x: 0, y: 0) == [0, 0, 0, 0])
        #expect(IconFixture.pixel(of: odd.png, x: 512, y: 512) == [255, 0, 0, 255])
    }

    @Test func aLinearGradientFill() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let fill = #""fill" : { "linear-gradient" : [ "srgb:1,0,0,1", "srgb:0,0,1,1" ] },"#
        try f.writeBundle("g.icon", json: Self.layers(#"{ "image-name" : "a.png" }"#, fill: fill), assets: ["a.png": IconFixture.png(width: 2, height: 2)])
        let rendered = try #require(render(f, "g.icon"))
        let top = try #require(IconFixture.pixel(of: rendered.png, x: 10, y: 2))
        let bottom = try #require(IconFixture.pixel(of: rendered.png, x: 10, y: 1021))
        #expect(top[0] > 240 && top[2] < 15)
        #expect(bottom[2] > 240 && bottom[0] < 15)
    }

    @Test func failures() throws {
        let f = try IconFixture()
        let outside = try IconFixture()
        defer {
            f.remove()
            outside.remove()
        }
        let png = IconFixture.png()
        // Missing asset.
        try f.writeBundle("missing.icon", json: Self.layers(#"{ "image-name" : "nope.png" }"#), assets: [:])
        // Traversal out of Assets/.
        try f.write("secret.png", data: png)
        try f.writeBundle("traversal.icon", json: Self.layers(#"{ "image-name" : "../../secret.png" }"#), assets: ["a.png": png])
        try f.writeBundle("slash.icon", json: Self.layers(#"{ "image-name" : "sub/a.png" }"#), assets: ["sub/a.png": png])
        // A symbolic link asset.
        try outside.write("a.png", data: png)
        try f.writeBundle("linked.icon", json: Self.layers(#"{ "image-name" : "a.png" }"#), assets: [:])
        try f.link("linked.icon/Assets/a.png", to: outside.root.appending(path: "a.png").path)
        // Malformed / wrong shape JSON, not an image, nothing visible.
        try f.writeBundle("malformed.icon", json: "{", assets: [:])
        try f.writeBundle("shape.icon", json: #"{"groups": 3}"#, assets: [:])
        try f.writeBundle("notimage.icon", json: Self.layers(#"{ "image-name" : "a.png" }"#), assets: ["a.png": Data("text".utf8)])
        try f.writeBundle("empty.icon", json: Self.layers(#"{ "image-name" : "a.png" }"#), assets: ["a.png": IconFixture.png(color: (0, 0, 0, 0))])
        try f.writeBundle("nolayers.icon", json: #"{"groups": []}"#, assets: [:])
        // A bundle outside the repo, a symlinked bundle, a file named .icon, a missing one.
        try outside.writeBundle("out.icon", json: Self.layers(#"{ "image-name" : "a.png" }"#), assets: ["a.png": png])
        try f.link("in.icon", to: outside.root.appending(path: "out.icon").path)
        try f.write("file.icon", data: png)
        for path in ["missing.icon", "traversal.icon", "slash.icon", "linked.icon", "malformed.icon", "shape.icon", "notimage.icon",
                     "empty.icon", "nolayers.icon", "in.icon", "file.icon", "gone.icon", "../x.icon", "/abs.icon"] {
            #expect(render(f, path) == nil, "\(path)")
        }
    }

    private func layerList(_ names: [String]) -> String {
        names.map { #"{ "image-name" : "\#($0)" }"# }.joined(separator: ",")
    }

    @Test func atMostSixtyFourLayers() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let png = IconFixture.png(width: 4, height: 4)
        try f.writeBundle("ok.icon", json: Self.layers(layerList(Array(repeating: "a.png", count: 64))), assets: ["a.png": png])
        try f.writeBundle("many.icon", json: Self.layers(layerList(Array(repeating: "a.png", count: 65))), assets: ["a.png": png])
        #expect(render(f, "ok.icon") != nil)
        #expect(render(f, "many.icon") == nil)
    }

    @Test func assetLimitsRefuseTheBundle() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let json = Self.layers(layerList(["a.png"]))
        try f.writeBundle("wide.icon", json: json, assets: ["a.png": IconFixture.png(width: 4097, height: 1)])
        try f.writeBundle("tall.icon", json: json, assets: ["a.png": IconFixture.png(width: 1, height: 4097)])
        try f.writeBundle("edge.icon", json: json, assets: ["a.png": IconFixture.png(width: 4096, height: 1)])
        try f.writeBundle("huge.icon", json: json, assets: ["a.png": Data(repeating: 0x41, count: IconComposerRenderer.maxAssetBytes + 1)])
        try f.writeBundle("nul.icon", json: Self.layers(#"{ "image-name" : "a\u0000.png" }"#), assets: ["a.png": IconFixture.png()])
        #expect(render(f, "edge.icon") != nil)
        for path in ["wide.icon", "tall.icon", "huge.icon", "nul.icon"] { #expect(render(f, path) == nil, "\(path)") }
    }

    /// The same asset used by several layers counts once against the budgets; distinct assets each count.
    @Test func theBundleBudgetsCountEachDistinctAssetOnce() throws {
        let f = try IconFixture()
        defer { f.remove() }
        let png = IconFixture.png(width: 8, height: 8)
        try f.writeBundle("same.icon", json: Self.layers(layerList(["a.png", "a.png", "a.png"])), assets: ["a.png": png])
        try f.writeBundle("distinct.icon", json: Self.layers(layerList(["a.png", "b.png", "c.png"])), assets: ["a.png": png, "b.png": png, "c.png": png])
        let bytes = IconComposerRenderer(maxBundleBytes: png.count * 2, maxBundlePixels: .max)
        #expect(IconComposerRenderer().render("distinct.icon", repositoryRoot: f.root).isSuccessResult)
        #expect(bytes.render("same.icon", repositoryRoot: f.root).isSuccessResult)
        #expect(!bytes.render("distinct.icon", repositoryRoot: f.root).isSuccessResult)
        let pixels = IconComposerRenderer(maxBundleBytes: .max, maxBundlePixels: 64 * 2)
        #expect(pixels.render("same.icon", repositoryRoot: f.root).isSuccessResult)
        #expect(!pixels.render("distinct.icon", repositoryRoot: f.root).isSuccessResult)
        #expect(IconComposerRenderer.defaultMaxBundleBytes == 32 * 1_048_576)
    }

    /// Over 1 MiB at one side: the next smaller side; none fits: a failure.
    @Test func anOutputOverOneMiBFallsBackToASmallerSideOrFails() throws {
        let f = try IconFixture()
        defer { f.remove() }
        try f.writeBundle("noise.icon", json: Self.layers(#"{ "image-name" : "n.png" }"#), assets: ["n.png": IconFixture.noisePNG(side: 1024)])
        #expect(IconComposerRenderer.defaultSides == [1024, 768, 512])
        guard case .failure = IconComposerRenderer(sides: [1024]).render("noise.icon", repositoryRoot: f.root) else {
            Issue.record("expected failure"); return
        }
        guard case .success(let small) = IconComposerRenderer(sides: [1024, 64]).render("noise.icon", repositoryRoot: f.root) else {
            Issue.record("expected render"); return
        }
        #expect(IconFixture.size(of: small.png)?.width == 64)
        #expect(small.png.count <= ConfigLoader.maxIconImageBytes)
    }
}

private extension Result {
    var isSuccessResult: Bool { if case .success = self { true } else { false } }
}
