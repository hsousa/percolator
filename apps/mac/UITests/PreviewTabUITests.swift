import PercolatorClient
import PercolatorProtocol
import XCTest

/// File preview tabs (#476, ADR 0004): a `preview.open` shows the file rendered in a side tab that follows its changes,
/// then the tab closes.
final class PreviewTabUITests: PercolatorUITestCase {
    /// Opens `path` in `session` as another client would (links and agents come later), returning the tab.
    private func openPreview(_ path: String, in session: SessionID) async throws -> PreviewTab {
        let (client, _) = try await daemon.connect()
        let answer = try await client.request(.previewOpen(PreviewOpenParams(sessionID: session, path: path)))
        await client.close()
        switch answer {
        case .previewTab(let tab): return tab
        case let other: throw HarnessError.timedOut("preview.open answered \(other)")
        }
    }

    /// Text inside `container` holding `text` (selectable text exposes it as `value`, plain text as `label`).
    private func text(_ text: String, in container: XCUIElement) -> XCUIElement {
        container.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    func testAMarkdownPreviewRendersFollowsChangesAndCloses() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let docs = seed.repo.appending(path: "docs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let file = docs.appending(path: "spec.md")
        try "# Spec\n\nFirst draft\n".write(to: file, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        let tab = try await openPreview("docs/spec.md", in: seed.root.id)
        let surfaceID = Surface.preview(tab.id).id
        XCTAssertTrue(element("tab-\(surfaceID)").waitForExistence(timeout: 10), "the preview tab never showed")
        let name = element("preview-name")
        XCTAssertEqual((name.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name.label, "spec.md")
        let markdown = element("preview-markdown")
        XCTAssertTrue(markdown.waitForExistence(timeout: 10), "the markdown wasn't rendered")
        XCTAssertTrue(text("First draft", in: markdown).waitForExistence(timeout: 10))
        XCTAssertTrue(element("preview-open-default").waitForExistence(timeout: 10), "This Mac's plain document offers Open in Default App")
        XCTAssertFalse(element("preview-save").exists, "Save… is for remote previews")

        // Live: the agent rewrites the file.
        try "# Spec\n\nSecond draft\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(text("Second draft", in: markdown).waitForExistence(timeout: 15), "the preview didn't follow the change")

        // Source toggle: the source in the editor (#1170), then rendered again.
        element("preview-source-toggle").click()
        let source = element("preview-editor")
        XCTAssertTrue(source.waitForExistence(timeout: 10), "Source didn't show the file's text")
        XCTAssertTrue(((source.value as? String) ?? "").contains("# Spec"), "the editor doesn't hold the source")
        element("preview-source-toggle").click()
        XCTAssertTrue(markdown.waitForExistence(timeout: 10))

        // Deleted: a banner over the last content; recreated: reloaded.
        try FileManager.default.removeItem(at: file)
        XCTAssertTrue(element("preview-deleted-banner").waitForExistence(timeout: 15), "no deleted banner")
        XCTAssertTrue(text("Second draft", in: markdown).exists, "the last content went away")
        try "# Spec\n\nThird draft\n".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertTrue(text("Third draft", in: markdown).waitForExistence(timeout: 15), "the recreated file wasn't reloaded")
        XCTAssertTrue(waitGone(element("preview-deleted-banner")), "the deleted banner stayed")

        // Close: the tab leaves the window and the daemon's layout.
        element("tab-\(surfaceID)").click()
        element("tab-close-\(surfaceID)").click()
        XCTAssertTrue(waitGone(element("tab-\(surfaceID)")), "the preview tab stayed")
        let home = seed.root.id
        _ = try await daemon.poll("the preview tab left the layout", timeout: .seconds(10)) {
            try await daemon.sessions().first { $0.id == home }?.previewTabs?.isEmpty ?? true ? true : nil
        }
    }

    /// #1572: a sound file shows the system player (its bytes ranged from the daemon); a file with only a container's
    /// first bytes says it can't play.
    func testAMediaFileShowsThePlayerAndABrokenOneSaysSo() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try Self.silence(seconds: 5).write(to: seed.repo.appending(path: "tone.wav"))
        try (Data([0x1A, 0x45, 0xDF, 0xA3]) + Data(count: 4096)).write(to: seed.repo.appending(path: "broken.mkv"))
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        _ = try await openPreview("tone.wav", in: seed.root.id)
        XCTAssertTrue(element("preview-media").waitForExistence(timeout: 15), "no player: \(element("preview-surface").debugDescription)")
        XCTAssertFalse(element("preview-placeholder-unplayable").waitForExistence(timeout: 2), "a playable sound was refused")
        XCTAssertTrue(element("preview-open-default").waitForExistence(timeout: 10), "media offers Open in Default App")
        // Opened beside the first, which stays selected.
        let broken = try await openPreview("broken.mkv", in: seed.root.id)
        let brokenTab = element("tab-\(Surface.preview(broken.id).id)")
        XCTAssertTrue(brokenTab.waitForExistence(timeout: 10))
        brokenTab.click()
        XCTAssertTrue(element("preview-placeholder-unplayable").waitForExistence(timeout: 15), "a broken video said nothing")
    }

    /// 16-bit mono PCM at 8 kHz.
    private static func silence(seconds: Int) -> Data {
        let count = UInt32(seconds * 16_000)
        var data = Data("RIFF".utf8)
        func number(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        number(36 + count)
        data.append(Data("WAVEfmt ".utf8))
        number(UInt32(16)); number(UInt16(1)); number(UInt16(1)); number(UInt32(8000)); number(UInt32(16_000)); number(UInt16(2)); number(UInt16(16))
        data.append(Data("data".utf8))
        number(count)
        data.append(Data(count: Int(count)))
        return data
    }

    /// #521 (ADR 0007): a previewed Markdown file's non-web link asks first, showing the real destination; Escape cancels.
    func testANonWebLinkInPreviewedMarkdownAsksFirst() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "# Hosts\n\n[Connect](ssh://root@example.invalid)\n".write(
            to: seed.repo.appending(path: "hosts.md"), atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("hosts.md", in: seed.root.id)
        let markdown = element("preview-markdown")
        XCTAssertTrue(markdown.waitForExistence(timeout: 10), "the markdown wasn't rendered")
        let link = markdown.links["Connect"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 10), "the link wasn't rendered")
        // A `Text` link run is exposed as a link element but reported not hittable (`LinkOpenUITests`): click its centre.
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()

        let sheet = app.sheets.firstMatch
        let ask = sheet.waitForExistence(timeout: 5) ? sheet : app.dialogs.firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5), "the link opened without asking")
        XCTAssertTrue(text("Open this link?", in: ask).exists)
        XCTAssertTrue(text("ssh://root@example.invalid", in: ask).exists, "the ask didn't show the destination")
        XCTAssertTrue(ask.buttons["Cancel"].exists && ask.buttons["Open"].exists)
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        XCTAssertTrue(waitGone(ask), "Escape didn't cancel")
    }

    /// Text of `element` as XCUITest reads it (label for plain text, value for selectable text).
    private func shown(_ element: XCUIElement) -> String {
        (element.value as? String).flatMap { $0.isEmpty ? nil : $0 } ?? element.label
    }

    private func wait(_ element: XCUIElement, toRead text: String, timeout: TimeInterval = 15) -> Bool {
        let reads = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ OR value == %@", text, text), object: element)
        return XCTWaiter().wait(for: [reads], timeout: timeout) == .completed
    }

    /// #1170 (ADR 0038): a workspace file's preview tab is its editor: typed text reaches the file through autosave and
    /// the status strip says Saved.
    func testATypedEditIsAutosavedAndTheStripSaysSaved() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let file = seed.repo.appending(path: "notes.txt")
        try "first line\n".write(to: file, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("notes.txt", in: seed.root.id)
        let editor = element("preview-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the text file didn't open in the editor")
        XCTAssertTrue(element("preview-status-strip").waitForExistence(timeout: 5), "no status strip")
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Saved"))
        XCTAssertEqual(shown(element("preview-status-line-ending")), "LF")
        XCTAssertEqual(shown(element("preview-status-encoding")), "UTF-8")
        XCTAssertFalse(element("preview-notice").exists, "a workspace file is editable: no notice")

        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("typed here")
        let typed = file
        _ = try await daemon.poll("the edit reached the file", timeout: .seconds(15)) {
            let text = try? String(contentsOf: typed, encoding: .utf8)
            return text == "first line\ntyped here" ? true : nil
        }
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Saved"), "the strip never settled on Saved")
        XCTAssertTrue(wait(element("preview-status-position"), toRead: "Ln 2, Col 11"))

        // Undo through the Edit menu's shortcut takes the typing back, and that is saved too.
        editor.typeKey("z", modifierFlags: .command)
        _ = try await daemon.poll("the undo reached the file", timeout: .seconds(15)) {
            let text = try? String(contentsOf: typed, encoding: .utf8)
            return text == "first line\n" ? true : nil
        }
    }

    /// #1170: a file outside the workspace (one the agent named, so in the session's read scope) shows the notice bar
    /// and stays read-only until Edit Anyway.
    func testAFileOutsideTheWorkspaceIsReadOnlyUntilEditAnyway() async throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "percolator-outside-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        let file = outside.appending(path: "elsewhere.txt")
        try "outside\n".write(to: file, atomically: true, encoding: .utf8)
        // The agent's reply names the file (ADR 0004: a touched path).
        let reply = "Look at `\(file.path)`."
        try installFakeClaude(turn: """
        {"type":"system","subtype":"init","cwd":"/work/project","session_id":"bcaaf952-1190-46ac-8fc4-cd91862b53be","tools":[],"mcp_servers":[],"model":"claude-haiku-5-5","permissionMode":"auto"}
        {"type":"assistant","message":{"id":"msg_touch","role":"assistant","content":[{"type":"text","text":"\(reply)"}]},"parent_tool_use_id":null}
        {"type":"result","subtype":"success","is_error":false,"result":"\(reply)","duration_ms":1,"total_cost_usd":0}

        """)
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRootAgent()
        let (client, _) = try await daemon.connect()
        try await client.prompt("hello", to: seed.root.agents[0].id)
        await client.close()
        // The reply lands in the transcript, then the path is in the read scope.
        let session = seed.root.id
        _ = try await daemon.poll("the agent's reply made the file readable", timeout: .seconds(20)) {
            (try? await self.openPreview(file.path, in: session)) != nil ? true : nil
        }

        let notice = element("preview-notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "no notice bar for a file outside the workspace")
        XCTAssertTrue(text("Outside this session's workspace", in: notice).exists)
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Read-only"))
        let editor = element("preview-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.click()
        editor.typeText("nope")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "outside\n", "a read-only file took a keystroke")

        element("preview-edit-anyway").click()
        XCTAssertTrue(waitGone(notice), "the notice stayed after Edit Anyway")
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Saved"))
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("edited")
        _ = try await daemon.poll("the unlocked edit reached the file", timeout: .seconds(15)) {
            (try? String(contentsOf: file, encoding: .utf8)) == "outside\nedited" ? true : nil
        }
    }

    /// #1175: a file Percolator can't write offers Save a Copy: a workspace folder and a name; a taken name asks before
    /// replacing; the copy is written and opens editable.
    func testAReadOnlyFileIsSavedAsAnEditableCopy() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let file = seed.repo.appending(path: "locked.txt")
        try "locked text\n".write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path) }
        try FileManager.default.createDirectory(at: seed.repo.appending(path: "docs"), withIntermediateDirectories: false)
        let copy = seed.repo.appending(path: "docs/locked copy.txt")
        try "an older copy\n".write(to: copy, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("locked.txt", in: seed.root.id)
        let notice = element("preview-notice")
        XCTAssertTrue(notice.waitForExistence(timeout: 15), "no notice bar for a file without write permission")
        XCTAssertTrue(text("no permission to write", in: notice).exists)
        let saveCopy = element("preview-save-copy")
        XCTAssertTrue(saveCopy.waitForExistence(timeout: 5), "no Save a Copy button")
        saveCopy.click()

        XCTAssertTrue(element("save-copy-sheet").waitForExistence(timeout: 5), "the Save a Copy sheet didn't open")
        let docs = element("save-copy-folder-docs")
        XCTAssertTrue(docs.waitForExistence(timeout: 10), "the workspace's folders weren't listed")
        docs.click()
        XCTAssertTrue(waitGone(docs), "didn't go into docs")
        XCTAssertTrue(element("save-copy-crumb-docs").waitForExistence(timeout: 5), "no breadcrumb for docs")
        XCTAssertEqual(shown(element("save-copy-name")), "locked copy.txt")
        element("save-copy-save").click()

        // The name is taken: nothing is written until Replace.
        let replace = app.buttons["Replace"].firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 10), "no replace confirmation for a taken name")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "an older copy\n")
        replace.click()
        _ = try await daemon.poll("the copy was written", timeout: .seconds(15)) {
            (try? String(contentsOf: copy, encoding: .utf8)) == "locked text\n" ? true : nil
        }
        XCTAssertTrue(waitGone(element("save-copy-sheet")), "the sheet stayed after saving")

        // The copy opened in its own tab, editable: no notice, and typing reaches it.
        XCTAssertTrue(waitGone(notice), "the copy's tab still shows a read-only notice")
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Saved"))
        let editor = element("preview-editor")
        editor.click()
        editor.typeKey(.downArrow, modifierFlags: .command)
        editor.typeText("mine")
        _ = try await daemon.poll("the edit reached the copy", timeout: .seconds(15)) {
            (try? String(contentsOf: copy, encoding: .utf8)) == "locked text\nmine" ? true : nil
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "locked text\n", "the original changed")
    }

    /// #1171: ⌥⌘F shows the native find bar with replace; Replace All is one edit (one ⌘Z takes it back). ⌘L opens the
    /// palette on `:`; `3:2` + Return moves the caret there.
    func testReplaceAllIsOneEditAndCommandLGoesToALine() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        let file = seed.repo.appending(path: "words.txt")
        let original = "alpha\nbeta alpha\ngamma alpha\n"
        try original.write(to: file, atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("words.txt", in: seed.root.id)
        let editor = element("preview-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the text file didn't open in the editor")
        XCTAssertTrue(wait(element("preview-status-save"), toRead: "Saved"))
        editor.click()

        // Find and replace: the find bar's search field, its replace field, Replace All.
        editor.typeKey("f", modifierFlags: [.command, .option])
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "⌥⌘F showed no find bar")
        search.click()
        search.typeText("alpha")
        let replace = app.textFields.matching(NSPredicate(format: "placeholderValue CONTAINS[c] 'replace'")).firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 5), "the find bar has no replace field")
        replace.click()
        replace.typeText("omega")
        let all = app.buttons["All"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "no Replace All button")
        all.click()
        _ = try await daemon.poll("Replace All reached the file", timeout: .seconds(15)) {
            (try? String(contentsOf: file, encoding: .utf8)) == "omega\nbeta omega\ngamma omega\n" ? true : nil
        }
        editor.click()
        editor.typeKey("z", modifierFlags: .command)
        _ = try await daemon.poll("one undo took every replacement back", timeout: .seconds(15)) {
            (try? String(contentsOf: file, encoding: .utf8)) == original ? true : nil
        }

        // Go to line: ⌘L in the editor is the palette on ":", never Open Location.
        editor.click()
        editor.typeKey("l", modifierFlags: .command)
        let field = element("palette-field")
        XCTAssertTrue(field.waitForExistence(timeout: 5), "⌘L opened no palette")
        XCTAssertEqual(field.value as? String, ":")
        field.typeText("3:2")
        XCTAssertTrue(element("palette-row-go-to-line").waitForExistence(timeout: 5), "no Go to line row")
        field.typeKey(.return, modifierFlags: [])
        waitUntilGone("palette-field")
        XCTAssertTrue(wait(element("preview-status-position"), toRead: "Ln 3, Col 2"), "the caret didn't move to line 3")
    }

    /// #1172: the strip's language pop-up ("Detected: …", then Plain Text and every language) and wrap toggle; View ▸
    /// Wrap Lines flips the same tab's wrap.
    func testTheLanguagePopUpAndWrapToggle() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try "let value = 1\n".write(to: seed.repo.appending(path: "main.swift"), atomically: true, encoding: .utf8)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))

        _ = try await openPreview("main.swift", in: seed.root.id)
        let editor = element("preview-editor")
        XCTAssertTrue(editor.waitForExistence(timeout: 15), "the Swift file didn't open in the editor")
        let language = element("preview-language")
        XCTAssertTrue(language.waitForExistence(timeout: 5), "no language pop-up in the strip")
        XCTAssertTrue(wait(language, toRead: "Swift"), "the detected language isn't shown")

        language.click()
        let detected = app.menuItems["Detected: Swift"].firstMatch
        XCTAssertTrue(detected.waitForExistence(timeout: 5), "no Detected row")
        XCTAssertFalse(detected.isEnabled, "the Detected row is a label")
        XCTAssertTrue(app.menuItems["Python"].firstMatch.exists, "a shipped language is missing")
        app.menuItems["Plain Text"].firstMatch.click()
        XCTAssertTrue(wait(language, toRead: "Plain Text"), "picking Plain Text didn't stick")

        let wrap = element("preview-wrap")
        XCTAssertTrue(wrap.waitForExistence(timeout: 5), "no wrap toggle in the strip")
        let wrapped = isOn(wrap)
        wrap.click()
        XCTAssertTrue(waitFor { self.isOn(wrap) != wrapped }, "the strip's toggle didn't flip wrap")

        // View ▸ Wrap Lines acts on the focused text preview: back to where it started.
        editor.click()
        app.menuBars.menuBarItems["View"].click()
        let item = app.menuBars.menuItems["Wrap Lines"].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "no View ▸ Wrap Lines")
        XCTAssertTrue(item.isEnabled, "Wrap Lines is off with a text preview focused")
        item.click()
        XCTAssertTrue(waitFor { self.isOn(wrap) == wrapped }, "View ▸ Wrap Lines didn't flip the tab's wrap")
        XCTAssertTrue(wait(language, toRead: "Plain Text"), "the language changed with wrap")
    }

    private func isOn(_ toggle: XCUIElement) -> Bool {
        if let number = toggle.value as? NSNumber { return number.boolValue }
        return (toggle.value as? String) == "1"
    }

    private func waitFor(timeout: TimeInterval = 5, _ condition: @escaping () -> Bool) -> Bool {
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
        return XCTWaiter().wait(for: [done], timeout: timeout) == .completed
    }
}
