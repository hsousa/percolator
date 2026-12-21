import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// Transcript file links, inline images and the picture viewer (#477, ADR 0004): a markdown link and a path code span open
/// the file's preview tab; an inline image's thumbnail opens the viewer sheet, whose Open in Sidebar opens the preview tab;
/// a tool result's picture opens the viewer too, and Escape closes it.
final class TranscriptFileLinksUITests: PercolatorUITestCase {
    /// A small solid PNG.
    private static func png(width: Int = 240, height: Int = 160) throws -> Data {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// A fake `claude` whose first turn reads `shot.png` (a tool result carrying the picture, id `toolu_read`), then answers
    /// with a link to `docs/spec.md`, the code span `docs/notes.md`, the inline image `shot.png` and `THE-END-MARKER`.
    private func installFileLinksFakeClaude(picture: Data) throws {
        let base64 = picture.base64EncodedString()
        let answer = #"Read [the spec](docs/spec.md) and `docs/notes.md`.\n\n![Screenshot](shot.png)\n\nTHE-END-MARKER"#
        let turn = daemon.home.appending(path: "file-links-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_read","role":"assistant","content":[{"type":"tool_use","id":"toolu_read","name":"Read","input":{"file_path":"shot.png"}}]},"parent_tool_use_id":null}
        {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_read","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(base64)"}}],"is_error":false}]},"parent_tool_use_id":null}
        {"type":"assistant","message":{"id":"msg_answer","role":"assistant","content":[{"type":"text","text":"\#(answer)"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-file-links")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// The shown preview tab names `name` (its toolbar's `preview-name`).
    private func expectPreview(named name: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "label == %@ OR value == %@", name, name)
        let shown = app.descendants(matching: .any).matching(identifier: "preview-name").matching(predicate).firstMatch
        XCTAssertTrue(shown.waitForExistence(timeout: 15), message, file: file, line: line)
    }

    private func link(_ label: String, in transcript: XCUIElement) -> XCUIElement {
        transcript.links.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
    }

    /// A `Text` link run is exposed as a link element but reported not hittable (`LinkOpenUITests`): click its centre.
    private func clickRun(_ link: XCUIElement) {
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
    }

    func testFileLinksOpenPreviewsAndPicturesOpenTheViewer() async throws {
        let picture = try Self.png()
        try installFileLinksFakeClaude(picture: picture)
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let docs = seed.repo.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try "# Spec\n\nThe plan\n".write(to: docs.appending(path: "spec.md"), atomically: true, encoding: .utf8)
        try "# Notes\n\nSome notes\n".write(to: docs.appending(path: "notes.md"), atomically: true, encoding: .utf8)
        try picture.write(to: seed.repo.appending(path: "shot.png"))

        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("show me")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        // A markdown link to a workspace path opens its preview tab.
        let spec = link("the spec", in: transcript)
        XCTAssertTrue(spec.waitForExistence(timeout: 10), "the spec link isn't a link")
        XCTAssertEqual(spec.identifier, "percolator-file:docs/spec.md")
        clickRun(spec)
        expectPreview(named: "spec.md", "the spec link didn't open its preview")

        // A code span naming a path is a link too.
        let notes = link("docs/notes.md", in: transcript)
        XCTAssertTrue(notes.waitForExistence(timeout: 10), "the code span isn't a link")
        clickRun(notes)
        expectPreview(named: "notes.md", "the code span didn't open its preview")

        // The inline image: a thumbnail read through the daemon; a click opens the viewer, Open in Sidebar the preview.
        let thumbnail = transcript.descendants(matching: .any).matching(identifier: "inline-image-shot.png").firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 15), "the inline image never showed")
        XCTAssertFalse(transcript.descendants(matching: .any).matching(identifier: "inline-image-unavailable").firstMatch.exists)
        thumbnail.click()
        let viewer = element("image-viewer")
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the viewer didn't open")
        XCTAssertTrue(viewer.descendants(matching: .any).matching(identifier: "preview-image").firstMatch.waitForExistence(timeout: 10))
        NSPasteboard.general.clearContents()
        element("image-viewer-copy").click()
        XCTAssertTrue(NSPasteboard.general.canReadObject(forClasses: [NSImage.self]), "Copy didn't put the picture on the pasteboard")
        element("image-viewer-open-sidebar").click()
        XCTAssertTrue(waitGone(viewer), "Open in Sidebar left the viewer open")
        expectPreview(named: "shot.png", "Open in Sidebar didn't open the picture's preview")

        // A tool result's picture opens the viewer as well; Escape closes it.
        openTurnFolds(in: transcript)
        let tool = transcript.descendants(matching: .any).matching(identifier: "tool-line-toolu_read").firstMatch
        XCTAssertTrue(tool.waitForExistence(timeout: 10))
        tool.click()
        let toolPicture = transcript.descendants(matching: .any).matching(identifier: "tool-picture-toolu_read-0").firstMatch
        XCTAssertTrue(toolPicture.waitForExistence(timeout: 10), "the tool row's picture isn't clickable")
        toolPicture.click()
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the tool picture didn't open the viewer")
        XCTAssertTrue(element("image-viewer-open-sidebar").exists, "a Read of a file offers Open in Sidebar")
        viewer.typeKey(" ", modifierFlags: [])
        XCTAssertTrue(waitGone(viewer), "Space didn't close the viewer")
        toolPicture.click()
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the tool picture didn't open the viewer again")
        viewer.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(viewer), "Escape didn't close the viewer")
    }

    /// #1522: a turn's generated images show under its reply with the fold closed; a thumbnail picks the large one, which
    /// opens the viewer, whose buttons and arrow keys step through them.
    func testGeneratedImagesShowInAGalleryAndTheViewerSteps() async throws {
        let base64 = try Self.png().base64EncodedString()
        let calls = (1 ... 3).map { index in
            #"""
            {"type":"assistant","message":{"id":"msg_\#(index)","role":"assistant","content":[{"type":"tool_use","id":"toolu_\#(index)","name":"imageGeneration","input":{}}]},"parent_tool_use_id":null}
            {"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_\#(index)","content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(base64)"}}],"is_error":false}]},"parent_tool_use_id":null}
            """#
        }.joined(separator: "\n")
        let turn = daemon.home.appending(path: "gallery-turn.jsonl")
        try #"""
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        \#(calls)
        {"type":"assistant","message":{"id":"msg_answer","role":"assistant","content":[{"type":"text","text":"THE-END-MARKER"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"Done.","duration_ms":1,"total_cost_usd":0}

        """#.write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-gallery")
        try "#!/bin/zsh -f\n\(Self.awaitPrompt)\ncat \(turn.path)\nwhile IFS= read -r input; do :; done\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])

        launchApp()
        selectRootAgent(timeout: 20)
        let field = element("composer-field")
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.click()
        field.typeText("draw three")
        element("composer-send").click()
        let transcript = app.scrollViews["transcript"].firstMatch
        XCTAssertTrue(transcript.staticTexts["THE-END-MARKER"].firstMatch.waitForExistence(timeout: 30), "the turn never finished")

        func picture(labelled label: String) -> XCUIElement {
            transcript.descendants(matching: .any).matching(identifier: "turn-gallery-picture")
                .matching(NSPredicate(format: "label == %@", label)).firstMatch
        }
        XCTAssertTrue(picture(labelled: "Generated image 3 of 3").waitForExistence(timeout: 15), "the newest image isn't the large one")
        let first = transcript.descendants(matching: .any).matching(identifier: "turn-gallery-image-1").firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 10), "no thumbnails")
        first.click()
        let picked = picture(labelled: "Generated image 1 of 3")
        XCTAssertTrue(picked.waitForExistence(timeout: 10), "the thumbnail didn't pick its image")

        picked.click()
        let viewer = element("image-viewer")
        XCTAssertTrue(viewer.waitForExistence(timeout: 10), "the large picture didn't open the viewer")
        func expectPosition(_ text: String, _ message: String) {
            let position = app.descendants(matching: .any).matching(identifier: "image-viewer-position")
                .matching(NSPredicate(format: "label == %@ OR value == %@", text, text)).firstMatch
            XCTAssertTrue(position.waitForExistence(timeout: 10), message)
        }
        expectPosition("1 of 3", "the viewer isn't on the picked image")
        XCTAssertFalse(element("image-viewer-previous").isEnabled)
        element("image-viewer-next").click()
        expectPosition("2 of 3", "Next didn't step")
        viewer.typeKey(.rightArrow, modifierFlags: [])
        expectPosition("3 of 3", "the right arrow didn't step")
        XCTAssertFalse(element("image-viewer-next").isEnabled)
        viewer.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(viewer), "Escape didn't close the viewer")
    }
}
