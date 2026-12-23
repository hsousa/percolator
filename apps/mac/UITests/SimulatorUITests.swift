import AppKit
import PercolatorProtocol
import XCTest

/// The simulator tab (#290) against `FakeSimulator`'s scripted `simctl` and worker (no Xcode simulator; VM lane).
final class SimulatorUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(simulators: true) }

    /// The side fraction of the narrow-pane tests (~229 pt of the VM's 1024 pt window): new layouts open the side region at
    /// half the window (#820), wide enough for the wide toolbar and for a zoomed phone to fit without panning.
    private static let narrowSide = 0.3

    /// Add > Simulator opens a tab with no device in the side region (~229 pt on the VM's 1024 pt window); picking the
    /// booted device persists it in the daemon's tab record. In that narrow pane the compact toolbar stays inside the
    /// window: the top bar holds the device button, Screenshot and Controls, Home/Lock/Rotate are direct buttons in the bottom
    /// bar (`simulator-bottom-bar`), a screenshot's toast takes a click on its close button, and
    /// Controls opens as a sheet with the read-back appearance; a change round-trips through the fake simctl and the
    /// Accessibility section shows the worker's missing-helper reason. Moving the tab to Main re-attaches the device and
    /// shows the wide toolbar. Shut Down then Erase asks first (Cancel erases nothing; Erase again then Erase in the alert
    /// erases). Closing the tab drops the record.
    func testASimulatorTabPicksADeviceAndChangesAppearance() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try await daemon.setSideFraction(Self.narrowSide, of: seed.root.id)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        XCTAssertTrue(element("simulator-not-booted").waitForExistence(timeout: 10), "a tab with no device asks for one")

        let deviceButton = element("simulator-device-button")
        XCTAssertTrue(deviceButton.waitForExistence(timeout: 5))
        XCTAssertTrue(deviceButton.label.contains("Choose Simulator"), "label: \(deviceButton.label)")
        deviceButton.click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        XCTAssertTrue(element("simulator-picker-device-\(FakeSimulator.off)").waitForExistence(timeout: 5))
        XCTAssertFalse(element("simulator-picker-erase").isEnabled)
        element("simulator-picker-device-\(FakeSimulator.booted)").click()

        let home = seed.root.id
        let tab = try await daemon.poll("the tab record names the booted device", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs?.first { $0.udid == FakeSimulator.booted }
        }
        XCTAssertTrue(deviceButton.waitForLabel(containing: "iPhone 17 Pro", timeout: 10), "label: \(deviceButton.label)")
        XCTAssertTrue(element("simulator-no-picture").waitForExistence(timeout: 10), "the fake worker has no framebuffer")
        let surface = element("simulator-surface")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(surface.frame.width, 300, "the tab is expected in the narrow side region: \(surface.frame)")
        assertInside(surface.frame, window, "the surface runs past the window")
        for id in ["simulator-device-button", "simulator-screenshot", "simulator-controls", "simulator-bottom-bar"] {
            XCTAssertTrue(element(id).waitForExistence(timeout: 5), "\(id) missing from the compact toolbar")
            assertInside(element(id).frame, surface.frame, "\(id) runs past the pane")
        }

        // Bottom bar: Home, Lock and Rotate are direct buttons inside it (enabled by the attached hid/rotation worker).
        let bottomBar = element("simulator-bottom-bar")
        for item in ["simulator-home", "simulator-lock", "simulator-rotate"] {
            let button = element(item)
            XCTAssertTrue(button.waitForEnabled(timeout: 10), "\(item) in the bottom bar is disabled")
            assertInside(button.frame, bottomBar.frame, "\(item) runs past the bottom bar")
            assertInside(button.frame, surface.frame, "\(item) runs past the pane")
        }
        for item in ["simulator-home", "simulator-rotate"] {
            element(item).click()
        }
        XCTAssertFalse(element("simulator-pose-hinge").exists, "a single-screen device has no hinge")
        XCTAssertFalse(app.sheets.buttons["OK"].exists, "a toolbar action showed an error alert")

        // Screenshot: the toast takes clicks inside the narrow pane.
        element("simulator-screenshot").click()
        XCTAssertTrue(element("simulator-toast").waitForExistence(timeout: 10), "a screenshot shows its toast")
        XCTAssertTrue(element("simulator-toast-save").exists)
        XCTAssertFalse(element("simulator-toast-reveal").exists, "nothing saved yet: no Reveal")
        assertInside(element("simulator-toast-close").frame, surface.frame, "the toast's close button runs past the pane")
        element("simulator-toast-close").click()
        waitUntilGone("simulator-toast", timeout: 5)

        // Controls: a popover from the button (#354); outside click / Esc dismiss it; pinning makes the persistent panel
        // (a sheet in the narrow pane).
        let controls = element("simulator-controls")
        controls.click()
        XCTAssertTrue(controls.waitForText(equalTo: "shown", timeout: 5), "Controls: \(String(describing: controls.value))")
        XCTAssertTrue(element("simulator-controls-popover").waitForExistence(timeout: 5))
        XCTAssertTrue(element("simulator-controls-panel").waitForExistence(timeout: 5))
        XCTAssertFalse(element("simulator-controls-sheet").exists, "the popover is no sheet")
        XCTAssertFalse(element("simulator-controls-close").exists, "a popover has no close button")

        // Click outside dismisses it (the window's title bar: the 320 pt popover covers the narrow pane's centre).
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.01)).click()
        waitUntilGone("simulator-controls-panel")
        XCTAssertTrue(controls.waitForText(equalTo: "hidden", timeout: 5), "Controls: \(String(describing: controls.value))")

        // Reopen: the worker's AX reason, the Light -> Dark round trip keeps the popover open.
        controls.click()
        XCTAssertTrue(element("simulator-controls-popover").waitForExistence(timeout: 5))
        let reason = element("simulator-ax-unavailable")
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(reason.waitForText(containing: "UI test", timeout: 5), "reason: \(reason.label) / \(String(describing: reason.value))")
        XCTAssertTrue(element("simulator-ax-retry").exists)
        let appearance = element("simulator-control-appearance")
        XCTAssertTrue(appearance.waitForText(equalTo: "Light", timeout: 10), "read back from the fake simctl")
        appearance.click()
        let dark = app.menuItems["Dark"]
        XCTAssertTrue(dark.waitForExistence(timeout: 5))
        dark.click()
        XCTAssertTrue(appearance.waitForText(equalTo: "Dark", timeout: 10), "read back from the fake simctl after the control")
        XCTAssertEqual(try daemon.fakeSimulatorValue(FakeSimulator.booted, "appearance"), "dark")
        XCTAssertTrue(element("simulator-controls-popover").exists, "applying a setting keeps the popover open")

        // Pin: the popover closes and the persistent sheet appears inside the pane.
        element("simulator-controls-pin").click()
        XCTAssertTrue(element("simulator-controls-sheet").waitForExistence(timeout: 5),
                      "a narrow pane pins as a sheet; value=\(String(describing: controls.value))")
        waitUntilGone("simulator-controls-popover")
        XCTAssertTrue(controls.waitForText(equalTo: "pinned", timeout: 5), "Controls: \(String(describing: controls.value))")
        XCTAssertTrue(element("simulator-controls-panel").exists)
        assertInside(element("simulator-controls-sheet").frame, surface.frame, "the controls sheet runs past the pane")
        assertInside(element("simulator-controls-close").frame, surface.frame, "Close Controls runs past the pane")

        // Unpin: back to the popover; Esc dismisses it.
        element("simulator-controls-pin").click()
        XCTAssertTrue(element("simulator-controls-popover").waitForExistence(timeout: 5), "unpinning reopens the popover")
        waitUntilGone("simulator-controls-sheet")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("simulator-controls-panel")
        XCTAssertTrue(controls.waitForText(equalTo: "hidden", timeout: 5), "Controls: \(String(describing: controls.value))")

        // Reopen, pin, close with the X: everything gone.
        controls.click()
        XCTAssertTrue(element("simulator-controls-pin").waitForExistence(timeout: 5))
        element("simulator-controls-pin").click()
        XCTAssertTrue(element("simulator-controls-close").waitForExistence(timeout: 5))
        element("simulator-controls-close").click()
        waitUntilGone("simulator-controls-panel")
        XCTAssertFalse(element("simulator-controls-sheet").exists)
        XCTAssertFalse(element("simulator-controls-popover").exists)

        // Move to Main: the move makes a new view, so the device detaches and attaches again; the wider pane shows the
        // wide toolbar.
        element("tab-simulator:\(tab.id)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        let moveByID = element("tab-move-main")
        let moveToMain = moveByID.waitForExistence(timeout: 5) ? moveByID : app.menuItems["Move to Main"]
        XCTAssertTrue(moveToMain.waitForExistence(timeout: 5), "the tab's menu has no Move to Main")
        moveToMain.click()
        _ = try await daemon.poll("the tab moved to main", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.layout?.main.contains(.simulator(tab.id)) == true ? true : nil
        }
        XCTAssertTrue(element("simulator-no-picture").waitForExistence(timeout: 10), "the moved tab shows the device again")
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "the moved tab attached again (wide toolbar)")
        assertInside(surface.frame, window, "the moved surface runs past the window")

        // Shut Down, then Erase: the alert opens only once the popover closed; Cancel erases nothing.
        deviceButton.click()
        XCTAssertTrue(element("simulator-picker-shutdown").waitForEnabled(timeout: 5))
        element("simulator-picker-shutdown").click()
        XCTAssertTrue(element("simulator-not-booted").waitForExistence(timeout: 10), "a shut down device covers the picture")
        XCTAssertEqual(try daemon.fakeSimulatorValue(FakeSimulator.booted, "state"), "Shutdown")
        eraseFromPicker()
        let confirm = element("simulator-erase-confirm")
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Erase asks first")
        let alert = app.sheets.firstMatch.exists ? app.sheets.firstMatch : app.dialogs.firstMatch
        alert.buttons["Cancel"].click()
        waitUntilGone("simulator-erase-confirm")
        XCTAssertNil(try daemon.fakeSimulatorValue(FakeSimulator.booted, "erased"), "Cancel erased the device")
        eraseFromPicker()
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "Erase asks again after a Cancel")
        confirm.click()
        _ = try await daemon.poll("the fake simctl erased the device", timeout: .seconds(10)) {
            try self.daemon.fakeSimulatorValue(FakeSimulator.booted, "erased")
        }

        // Closing the tab (device detached with its view) drops the record.
        element("tab-simulator:\(tab.id)").click()
        element("tab-close-simulator:\(tab.id)").click()
        _ = try await daemon.poll("the tab record is gone", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs == nil ? true : nil
        }
        waitUntilGone("simulator-surface")
    }

    /// Host keyboard forwarding (#348). The fake worker advertises `framebuffer` + `keyboard` (`enableFakeFramebuffer`: a
    /// ring that does not exist, so the picture is black but the input layer is mounted). A click on the picture
    /// focuses it; typed text and Return reach the worker's `text` op in order (one call per key event, text before the
    /// key), and Cmd+V sends the pasteboard's ASCII text.
    func testTypingAndPastingIntoTheFocusedSimulatorPicture() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.booted)").click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "the device attached")
        XCTAssertFalse(element("simulator-no-picture").exists, "the fake worker advertises a framebuffer")

        element("simulator-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()

        app.typeText("hello 42\r")
        let typed = try await daemon.poll("the fake worker received the typed text and Return", timeout: .seconds(15)) {
            let calls = try self.recordedTextCalls()
            return calls.map(\.text).joined() == "hello 42" && calls.last?.keys == "return" ? calls : nil
        }
        XCTAssertEqual(typed.map(\.text).joined(), "hello 42")

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString("pasted-text", forType: .string)
        app.typeKey("v", modifierFlags: .command)
        _ = try await daemon.poll("the fake worker received the pasted text", timeout: .seconds(15)) {
            try self.recordedTextCalls().contains { $0.text == "pasted-text" } ? true : nil
        }
    }

    /// Pointer (#1544): offered only by a device with one. On, the device's pointer follows the mouse over the picture
    /// without a click, a click presses its button and is no touch; off, a click is a finger again.
    func testPointerFollowsTheMouseOverThePicture() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        try daemon.enableFakePointer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        let toggle = element("simulator-pointer")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.click()
        XCTAssertTrue(toggle.isSelected)
        try await waitForPointer("the device gets its pointer") { $0 == ["begin"] }

        let picture = element("simulator-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        picture.hover()
        try await waitForPointer("it follows the mouse") { $0.contains("move") }
        XCTAssertFalse(try pointerEvents().contains("buttons 1"))
        picture.click()
        try await waitForPointer("a click is the device's") { $0.contains("buttons 1") && $0.contains("buttons 0") }
        XCTAssertTrue(try touches().isEmpty)

        toggle.click()
        try await waitForPointer("off, the pointer goes") { $0.last == "end" }
        picture.click()
        _ = try await daemon.poll("the mouse is a finger again", timeout: .seconds(10)) { try self.touches().isEmpty ? nil : true }
        XCTAssertEqual(try pointerEvents().last, "end")
    }

    /// The iPad's pointer follows the mouse to every edge of the picture (#1544): it once stopped short of the bottom and
    /// right ones, by as much as the device's frame is wide there.
    func testPointerReachesEveryEdgeOfThePicture() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        try daemon.enableFakePointer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        let toggle = element("simulator-pointer")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        toggle.click()
        try await waitForPointer("the device gets its pointer") { $0 == ["begin"] }

        let surface = element("simulator-surface")
        let middle = surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        // Two points tell how the picture is scaled.
        let first = try await devicePoint(hovering: middle, "the middle")
        let second = try await devicePoint(hovering: middle.withOffset(CGVector(dx: 40, dy: 40)), "40 pt on")
        let width = 40 / (second.x - first.x), height = 40 / (second.y - first.y)
        for target in [CGPoint(x: 0.5, y: 0.99), CGPoint(x: 0.98, y: 0.5), CGPoint(x: 0.5, y: 0.01), CGPoint(x: 0.02, y: 0.5)] {
            let offset = CGVector(dx: (target.x - first.x) * width, dy: (target.y - first.y) * height)
            let reached = try await devicePoint(hovering: middle.withOffset(offset), "\(target)")
            XCTAssertEqual(reached.x, target.x, accuracy: 0.02, "towards \(target)")
            XCTAssertEqual(reached.y, target.y, accuracy: 0.02, "towards \(target)")
        }
    }

    /// Where the device's pointer goes when the mouse moves to `place`.
    private func devicePoint(hovering place: XCUICoordinate, _ name: String) async throws -> CGPoint {
        let before = try pointerPlaces().count
        place.hover()
        // The hover's last move, once no more come.
        var last = before
        _ = try await daemon.poll("the device's pointer to reach \(name)", timeout: .seconds(10)) {
            let count = try self.pointerPlaces().count
            defer { last = count }
            return count > before && count == last ? true : nil
        }
        return try XCTUnwrap(pointerPlaces().last)
    }

    private func pointerPlaces() throws -> [CGPoint] {
        (try daemon.fakeSimulatorValue(FakeSimulator.booted, "pointer-at") ?? "").split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ").compactMap { Double($0) }
            return parts.count == 2 ? CGPoint(x: parts[0], y: parts[1]) : nil
        }
    }

    private func pointerEvents() throws -> [String] {
        (try daemon.fakeSimulatorValue(FakeSimulator.booted, "pointer") ?? "").split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private func waitForPointer(_ what: String, _ matches: @escaping ([String]) -> Bool) async throws {
        _ = try await daemon.poll(what, timeout: .seconds(10)) { try matches(self.pointerEvents()) ? true : nil }
    }

    /// The fake worker's `text` calls so far: one `T:<text>|K:<keys>` line each.
    private func recordedTextCalls() throws -> [(text: String, keys: String)] {
        guard let raw = try daemon.fakeSimulatorValue(FakeSimulator.booted, "text") else { return [] }
        return raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            guard line.hasPrefix("T:"), let bar = line.range(of: "|K:") else { return nil }
            return (String(line[line.index(line.startIndex, offsetBy: 2)..<bar.lowerBound]), String(line[bar.upperBound...]))
        }
    }

    /// A foldable device offers the poses in the bottom bar, a single-screen one does not. In the narrow side region
    /// (compact bar) `simulator-pose-closed|half|open` are direct buttons: Closed reaches the fake worker, which records
    /// the last angle; the slider and readout sit behind the `simulator-pose-hinge` popover. In Main (a pane of at least
    /// 600 pt, the controls panel closed) the slider and readout are inline and there is no hinge button: the pose buttons
    /// only send, the readout (`simulator-pose-readout`) moves only when the daemon reports the new hinge (Half Open =
    /// 90°, a value no earlier step showed), then Open. Picking the single-screen device drops the poses.
    /// The fake worker has no framebuffer, so the screen swap itself is covered by the worker's own tests.
    func testAFoldableSimulatorOffersPoseAndFolds() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.duo)").click()

        // Side region = compact bar: Closed is a direct button; slider and readout only behind the hinge popover.
        let closed = element("simulator-pose-closed")
        XCTAssertTrue(closed.waitForEnabled(timeout: 10), "the side region shows the compact bar with the poses")
        XCTAssertFalse(element("simulator-pose-slider").exists, "the compact bar has no inline slider")
        closed.click()
        _ = try await daemon.poll("the fake worker received the compact fold", timeout: .seconds(10)) {
            (try? self.daemon.fakeSimulatorValue(FakeSimulator.duo, "fold")) == "0.000" ? true : nil
        }
        let hingeButton = element("simulator-pose-hinge")
        XCTAssertTrue(hingeButton.waitForEnabled(timeout: 5), "the compact bar opens the hinge in a popover")
        hingeButton.click()
        XCTAssertTrue(element("simulator-pose-slider").waitForExistence(timeout: 5), "the popover holds the slider")
        XCTAssertTrue(element("simulator-pose-readout").waitForText(equalTo: "0°", timeout: 10), "readout follows the Closed fold")
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("simulator-pose-slider", timeout: 5)

        // Move to Main (wide bar): the slider and readout inline, no hinge button.
        let home = seed.root.id
        let tab = try await daemon.poll("the tab record names the Duo", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs?.first { $0.udid == FakeSimulator.duo }
        }
        element("tab-simulator:\(tab.id)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        let moveByID = element("tab-move-main")
        let moveToMain = moveByID.waitForExistence(timeout: 5) ? moveByID : app.menuItems["Move to Main"]
        XCTAssertTrue(moveToMain.waitForExistence(timeout: 5))
        moveToMain.click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "wide bar")
        // The surface reaches Main's width only once the emptied side region has closed: wait for it, never read it once
        // (#789: read mid-relayout under memory pressure it was 534 wide).
        let surface = element("simulator-surface")
        XCTAssertTrue(surface.waitFor(NSPredicate { _, _ in surface.frame.width >= 600 }, timeout: 10),
                      "Main is expected to be wide enough for the inline hinge: \(surface.frame)")
        XCTAssertTrue(element("simulator-pose-closed").waitForEnabled(timeout: 10), "the Duo offers the poses")
        XCTAssertTrue(element("simulator-pose-open").exists && element("simulator-pose-slider").waitForExistence(timeout: 5))
        XCTAssertFalse(element("simulator-pose-hinge").exists, "the wide bar has the hinge inline")
        let readout = element("simulator-pose-readout")
        XCTAssertTrue(readout.waitForExistence(timeout: 5))

        element("simulator-pose-half").click()
        _ = try await daemon.poll("the fake worker received Half Open", timeout: .seconds(10)) {
            (try? self.daemon.fakeSimulatorValue(FakeSimulator.duo, "fold")) == "90.000" ? true : nil
        }
        XCTAssertTrue(readout.waitForText(equalTo: "90°", timeout: 10),
                      "the readout follows the reported hinge: \(String(describing: readout.value))")

        element("simulator-pose-open").click()
        _ = try await daemon.poll("the fake worker received Open", timeout: .seconds(10)) {
            (try? self.daemon.fakeSimulatorValue(FakeSimulator.duo, "fold")) == "180.000" ? true : nil
        }
        XCTAssertTrue(readout.waitForText(equalTo: "180°", timeout: 10), "readout: \(String(describing: readout.value))")
        XCTAssertFalse(app.sheets.buttons["OK"].exists, "a fold showed an error alert")

        // The single-screen device has no poses.
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.booted)").click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "the single-screen device attached")
        waitUntilGone("simulator-pose-closed", timeout: 10)
        waitUntilGone("simulator-pose-readout", timeout: 5)
    }

    // MARK: Device frames (#351)

    /// iPhone 17 Pro has a fixture chrome (`FakeSimulator.writeChrome`): the daemon renders its frame, the surface draws it
    /// around the (black) picture (`simulator-frame`, value `image:<frame id>` = the decoded PNG is drawn, not the
    /// stand-in `bezel:<id>` or the `fallback` body), inside the pane. A click at
    /// the frame's centre lands as a touch at the picture's centre and a click on the bezel sends nothing (the touch layer
    /// covers only the screen). The controls popover's "Show device frame" (`simulator-frame-toggle`) hides the frame;
    /// the picture stays (the same centre click still maps to the centre), and turning it on brings the frame back.
    func testADeviceFrameSurroundsThePictureAndTheToggleHidesIt() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        XCTAssertFalse(element("simulator-no-picture").exists, "the fake worker advertises a framebuffer")

        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitForExistence(timeout: 15), "the device frame is drawn")
        XCTAssertTrue(frame.waitFor(Self.drawnImage, timeout: 15),
                      "the daemon's frame image is drawn: \(String(describing: frame.value))")
        let frameID = frame.value as? String
        let surface = element("simulator-surface")
        assertInside(frame.frame, surface.frame, "the frame runs past the pane")
        XCTAssertGreaterThan(frame.frame.height, frame.frame.width, "a portrait phone frame: \(frame.frame)")

        // The centre of the frame is the centre of the picture (symmetric fixture bezel).
        frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let first = try await waitForTouch(after: 0)
        XCTAssertEqual(first.x, 0.5, accuracy: 0.04, "a centre click maps to the picture's centre: \(first)")
        XCTAssertEqual(first.y, 0.5, accuracy: 0.04, "a centre click maps to the picture's centre: \(first)")
        // A click on the bezel's top edge (outside the screen) sends no touch.
        let before = try touches().count
        frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.003)).click()
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(try touches().count, before, "the bezel takes no touches")

        // Hide the frame from the controls popover: the frame goes, the picture stays.
        element("simulator-controls").click()
        XCTAssertTrue(element("simulator-controls-popover").waitForExistence(timeout: 5))
        let toggle = element("simulator-frame-toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), "the display section offers the frame toggle")
        toggle.click()
        waitUntilGone("simulator-frame", timeout: 5)
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("simulator-controls-popover", timeout: 5)
        XCTAssertFalse(element("simulator-no-picture").exists, "the picture stays without the frame")
        let count = try touches().count
        surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        let unframed = try await waitForTouch(after: count)
        XCTAssertEqual(unframed.x, 0.5, accuracy: 0.06, "\(unframed)")

        // And back on: the same frame again.
        element("simulator-controls").click()
        XCTAssertTrue(element("simulator-frame-toggle").waitForExistence(timeout: 5))
        element("simulator-frame-toggle").click()
        XCTAssertTrue(element("simulator-frame").waitForExistence(timeout: 5), "the toggle brings the frame back")
        XCTAssertTrue(element("simulator-frame").waitFor(NSPredicate(format: "value == %@", frameID ?? ""), timeout: 5),
                      "the same frame image again: \(String(describing: element("simulator-frame").value))")
        app.typeKey(.escape, modifierFlags: [])
    }

    /// Rotate eases (#349): after `simulator-rotate` the framed picture ends landscape (the animation settles on the end
    /// state), and a click once it settled lands where it was made on the rotated picture: touches are normalized in the
    /// DISPLAYED orientation (no inverse rotation; the worker maps to HID), so a click at 0.25 of the landscape frame's
    /// width reports x ~ 0.25, y ~ 0.5. Clicks made while the pose animates are dropped by the touch layer by design
    /// (unit-tested), so the click is repeated until one is recorded.
    func testATapAfterRotateSettlesLandsOnTheRotatedPicture() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitForExistence(timeout: 15), "the device frame is drawn")
        XCTAssertGreaterThan(frame.frame.height, frame.frame.width, "portrait before the rotation: \(frame.frame)")

        element("simulator-rotate").click()
        let settled = NSPredicate { _, _ in frame.frame.width > frame.frame.height }
        let landscape = XCTNSPredicateExpectation(predicate: settled, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [landscape], timeout: 15), .completed,
                       "the framed picture ends landscape: \(frame.frame)")

        let count = try touches().count
        var tap: (x: Double, y: Double)?
        for _ in 0..<5 where tap == nil {
            frame.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5)).click()
            tap = try? await daemon.poll("the fake worker received a touch", timeout: .seconds(2)) {
                try self.touches().dropFirst(count).first { $0.phase == "down" }.map { (x: $0.x, y: $0.y) }
            }
        }
        let landed = try XCTUnwrap(tap, "a click after the pose settled reaches the worker")
        XCTAssertEqual(landed.x, 0.25, accuracy: 0.1, "the tap lands where it was made on the rotated picture: \(landed)")
        XCTAssertEqual(landed.y, 0.5, accuracy: 0.1, "\(landed)")
    }

    /// The Duo's two screens have their own frames: open (hinge 180 at start) draws the inner frame's image, Closed swaps
    /// to the cover frame's image (another id inside `image:`), Open swaps back.
    func testAFoldablesFrameFollowsItsPose() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.duo)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.duo)
        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitForExistence(timeout: 15), "the Duo's frame is drawn")
        XCTAssertTrue(frame.waitFor(Self.drawnImage, timeout: 15), "\(String(describing: frame.value))")
        let inner = try XCTUnwrap(frame.value as? String)

        let closed = element("simulator-pose-closed")
        XCTAssertTrue(closed.waitForEnabled(timeout: 10))
        closed.click()
        XCTAssertTrue(frame.waitFor(NSPredicate(format: "value BEGINSWITH %@ AND value != %@", "image:", inner),
                                    timeout: 15), "closed shows the cover frame's image: \(String(describing: frame.value))")
        let cover = try XCTUnwrap(frame.value as? String)
        XCTAssertNotEqual(cover, inner)

        element("simulator-pose-open").click()
        XCTAssertTrue(frame.waitFor(NSPredicate(format: "value == %@", inner), timeout: 15),
                      "open shows the inner frame again: \(String(describing: frame.value))")
    }

    /// `simulator-frame` draws the daemon's decoded PNG (`image:<id>`, never the stand-in `bezel:<id>` or `fallback`).
    private static let drawnImage = NSPredicate(format: "value BEGINSWITH %@ AND value != %@", "image:", "image:")

    /// Add > Simulator, then pick `udid` in the picker; returns once the device attached (Home enabled).
    private func openSimulatorTab(picking udid: String) {
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(udid)").click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "the device attached")
    }

    /// The fixture frame's `power` button is clickable (#1371): `simulator-frame-button-lock` sits on the drawn button,
    /// outside the touch layer; a click presses `lock` on the device and sends no touch. Hiding the frame removes it.
    func testAFrameButtonPressesItsDeviceButton() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitFor(Self.drawnImage, timeout: 15), "\(String(describing: frame.value))")

        let lock = element("simulator-frame-button-lock")
        XCTAssertTrue(lock.waitForEnabled(timeout: 10), "the frame's power button is offered")
        XCTAssertGreaterThan(lock.frame.minX, frame.frame.midX, "power sits on the right edge: \(lock.frame) in \(frame.frame)")
        let touchesBefore = try touches().count
        lock.hover()
        lock.click()
        _ = try await daemon.poll("the fake worker received a lock press", timeout: .seconds(10)) {
            try self.daemon.fakeSimulatorValue(FakeSimulator.booted, "button")?.split(separator: "\n").contains("lock") == true ? true : nil
        }
        XCTAssertEqual(try touches().count, touchesBefore, "a frame button sends no touch")

        element("simulator-controls").click()
        let toggle = element("simulator-frame-toggle")
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        toggle.click()
        waitUntilGone("simulator-frame-button-lock", timeout: 5)
    }

    /// The fake worker's `touch` events for the booted phone so far: `(phase, x, y)` each.
    private func touches(_ udid: String = FakeSimulator.booted) throws -> [(phase: String, x: Double, y: Double)] {
        guard let raw = try daemon.fakeSimulatorValue(udid, "touch") else { return [] }
        return raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ")
            guard parts.count == 3, let x = Double(parts[1]), let y = Double(parts[2]) else { return nil }
            return (String(parts[0]), x, y)
        }
    }

    /// A device registered to the session's checkout in xcslot's `sims.json` shows under "This session" (#1021).
    func testThePickerListsTheSessionsOwnSimulatorFirst() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try daemon.registerSimulator(FakeSimulator.off, worktree: seed.repo.path)
        launchApp()
        selectRoot(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        addTab("simulator")
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        let header = element("simulatorPicker.section.session")
        XCTAssertTrue(header.waitForExistence(timeout: 10), "no This session section")
        let own = element("simulator-picker-device-\(FakeSimulator.off)")
        let other = element("simulator-picker-device-\(FakeSimulator.booted)")
        XCTAssertTrue(own.waitForExistence(timeout: 5))
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        XCTAssertLessThan(header.frame.minY, own.frame.minY)
        XCTAssertLessThan(own.frame.minY, other.frame.minY, "the session's device comes before the booted ones")
    }

    /// The first `down` after the first `count` recorded events.
    private func waitForTouch(after count: Int) async throws -> (x: Double, y: Double) {
        try await daemon.poll("the fake worker received a touch", timeout: .seconds(10)) {
            try self.touches().dropFirst(count).first { $0.phase == "down" }.map { (x: $0.x, y: $0.y) }
        }
    }

    private func assertInside(_ inner: CGRect, _ outer: CGRect, _ message: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(inner.minX >= outer.minX - 0.5 && inner.maxX <= outer.maxX + 0.5, "\(message): \(inner) in \(outer)",
                      file: file, line: line)
    }

    private func eraseFromPicker() {
        element("simulator-device-button").click()
        let erase = element("simulator-picker-erase")
        XCTAssertTrue(erase.waitForEnabled(timeout: 10), "a shut down device can be erased")
        erase.click()
    }

    // MARK: Zoom and fold pose (#292)

    /// Zoom (compact bar: the `simulator-zoom-menu`) scales the device about the pane's centre; a click on the same spot
    /// of the drawn device lands on the same device point as before zooming (the touch maps through the zoom); the zoom
    /// hint shows while zoomed. A scroll pans the zoomed device and sends no touch. ⌘0 (picture focused) fits again.
    func testZoomKeepsTapsOnTheDrawnPointPansWithAScrollAndFits() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        try await daemon.setSideFraction(Self.narrowSide, of: seed.root.id)
        openSimulatorTab(picking: FakeSimulator.booted)
        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitForExistence(timeout: 15), "the device frame is drawn")
        let fitted = frame.frame
        let spot = CGVector(dx: 0.5, dy: 0.4)

        var count = try touches().count
        frame.coordinate(withNormalizedOffset: spot).click()
        let before = try await waitForTouch(after: count)

        let menu = element("simulator-zoom-menu")
        XCTAssertTrue(menu.waitForEnabled(timeout: 10), "the compact bar zooms from a menu")
        menu.click()
        let zoomIn = app.menuItems["Zoom In"]
        XCTAssertTrue(zoomIn.waitForExistence(timeout: 5))
        zoomIn.click()
        let grown = NSPredicate { _, _ in frame.frame.width > fitted.width * 1.4 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: grown, object: nil)], timeout: 10), .completed,
                       "zoomed in: \(frame.frame) vs \(fitted)")
        XCTAssertTrue(element("simulator-zoom-hint").waitForExistence(timeout: 5), "the hint says how to move around")

        count = try touches().count
        frame.coordinate(withNormalizedOffset: spot).click()
        let after = try await waitForTouch(after: count)
        XCTAssertEqual(after.x, before.x, accuracy: 0.03, "the same drawn spot is the same device point: \(after) vs \(before)")
        XCTAssertEqual(after.y, before.y, accuracy: 0.03, "\(after) vs \(before)")

        // Zoomed in, a scroll pans (no touch): the narrow pane is narrower than the zoomed phone, so it moves sideways.
        // (⌘-drag pans too: unit-tested on the touch layer; a synthesized ⌘-drag never moved the VM's pointer.)
        let zoomed = frame.frame
        count = try touches().count
        element("simulator-surface").scroll(byDeltaX: 40, deltaY: 0)
        let panned = NSPredicate { _, _ in abs(frame.frame.minX - zoomed.minX) > 15 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: panned, object: nil)], timeout: 10), .completed,
                       "a scroll panned the zoomed device: \(frame.frame) vs \(zoomed)")
        XCTAssertFalse(try touches().dropFirst(count).contains { $0.phase == "down" }, "a pan is no touch")

        // The picture has keyboard focus (it was clicked): ⌘0 fits.
        app.typeKey("0", modifierFlags: .command)
        let back = NSPredicate { _, _ in abs(frame.frame.width - fitted.width) < 2 && abs(frame.frame.minY - fitted.minY) < 2 }
        XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: back, object: nil)], timeout: 10), .completed,
                       "fitted again: \(frame.frame) vs \(fitted)")
        waitUntilGone("simulator-zoom-hint", timeout: 5)
    }

    /// Half Open draws the Duo's inner screen bent (the moving half tilted, the stationary half flat): the frame is still
    /// the inner one, and a click on the flat half lands there (the touch maps through the fold). Closed then shows the
    /// cover.
    func testAHalfOpenDuoIsDrawnBentAndTakesTapsOnItsFlatHalf() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.duo)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.duo)
        let frame = element("simulator-frame")
        XCTAssertTrue(frame.waitFor(Self.drawnImage, timeout: 15), "\(String(describing: frame.value))")
        let inner = try XCTUnwrap(frame.value as? String)

        let half = element("simulator-pose-half")
        XCTAssertTrue(half.waitForEnabled(timeout: 10))
        half.click()
        _ = try await daemon.poll("the fake worker received Half Open", timeout: .seconds(10)) {
            (try? self.daemon.fakeSimulatorValue(FakeSimulator.duo, "fold")) == "90.000" ? true : nil
        }
        let count = try touches(FakeSimulator.duo).count
        var tap: (x: Double, y: Double)?
        for _ in 0..<5 where tap == nil {
            frame.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).click()
            tap = try? await daemon.poll("the fake worker received a touch", timeout: .seconds(2)) {
                try self.touches(FakeSimulator.duo).dropFirst(count).first { $0.phase == "down" }.map { (x: $0.x, y: $0.y) }
            }
        }
        let landed = try XCTUnwrap(tap, "a click on the flat half reaches the worker once the fold settled")
        XCTAssertGreaterThan(landed.y, 0.5, "the flat half is the lower one: \(landed)")
        XCTAssertEqual(frame.value as? String, inner, "half open still draws the inner frame")

        element("simulator-pose-closed").click()
        XCTAssertTrue(frame.waitFor(NSPredicate(format: "value BEGINSWITH %@ AND value != %@", "image:", inner), timeout: 15),
                      "closed shows the cover frame: \(String(describing: frame.value))")
    }

    // MARK: Full resolution (#312)

    /// The clipboard's PNG size, 0 when it holds none.
    private func clipboardPNGBytes() -> Int { NSPasteboard.general.data(forType: .png)?.count ?? 0 }

    private func waitForClipboard(_ description: String, timeout: TimeInterval = 20, _ matches: (Int) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if matches(clipboardPNGBytes()) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        XCTFail("\(description): clipboard PNG is \(clipboardPNGBytes()) bytes")
        return false
    }

    /// A native checkbox's `value` is the number 1/0 (our own accessibility value is ignored); nil when neither.
    private func isOn(_ element: XCUIElement) -> Bool? {
        switch element.value {
        case let number as NSNumber: number.intValue == 1 ? true : number.intValue == 0 ? false : nil
        case let text as String: text == "1" ? true : text == "0" ? false : nil
        default: nil
        }
    }

    private func waitForChecked(_ element: XCUIElement, _ expected: Bool, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isOn(element) == expected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return isOn(element) == expected
    }

    /// A screenshot above the inline limit (8 MiB) comes back downscaled; the toast offers "Full resolution", off by
    /// default (clipboard = the downscaled copy). On loads the daemon's full capture and copies it; off copies the inline
    /// one back.
    func testAnOversizedScreenshotOffersFullResolutionForSaveAndCopy() async throws {
        let limit = 8 << 20
        try daemon.enableLargeScreenshot(udid: FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        NSPasteboard.general.clearContents()

        element("simulator-screenshot").click()
        XCTAssertTrue(element("simulator-toast").waitForExistence(timeout: 30), "a screenshot shows its toast")
        let toggle = element("simulator-toast-fullres")
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "an oversized screenshot offers full resolution")
        XCTAssertTrue(waitForChecked(toggle, false, timeout: 5), "value: \(String(describing: toggle.value))")
        XCTAssertTrue(waitForClipboard("the inline copy is on the clipboard") { $0 > 0 && $0 < limit })

        toggle.click()
        XCTAssertTrue(waitForChecked(toggle, true, timeout: 30), "value: \(String(describing: toggle.value))")
        XCTAssertTrue(waitForClipboard("the full capture is on the clipboard") { $0 > limit })
        XCTAssertFalse(element("simulator-toast-fullres-error").exists)

        toggle.click()
        XCTAssertTrue(waitForChecked(toggle, false, timeout: 10), "value: \(String(describing: toggle.value))")
        XCTAssertTrue(waitForClipboard("the inline copy is back on the clipboard") { $0 > 0 && $0 < limit })
    }

    /// The default 1x1 fake screenshot is its own original: no toggle.
    func testASmallScreenshotShowsNoFullResolutionToggle() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        element("simulator-screenshot").click()
        XCTAssertTrue(element("simulator-toast").waitForExistence(timeout: 10), "a screenshot shows its toast")
        XCTAssertTrue(element("simulator-toast-save").exists)
        XCTAssertFalse(element("simulator-toast-fullres").exists, "a screenshot that was not downscaled has no toggle")
    }

    /// Save… (#392) opens a save panel as a sheet on the window; Save writes the PNG and the toast names where it went.
    func testSaveFromTheToastShowsAPanelAndConfirmsTheFile() async throws {
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        openSimulatorTab(picking: FakeSimulator.booted)
        element("simulator-screenshot").click()
        XCTAssertTrue(element("simulator-toast").waitForExistence(timeout: 10), "a screenshot shows its toast")
        element("simulator-toast-save").click()

        let sheet = app.sheets.firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 10), "Save… shows the save panel as a sheet on the window")
        XCTAssertTrue(element("simulator-toast").exists, "the toast stays while the panel is up")
        sheet.buttons["OKButton"].click()

        let saved = element("simulator-toast-saved")
        XCTAssertTrue(saved.waitForExistence(timeout: 10), "the toast confirms the saved file")
        let path = try XCTUnwrap(saved.value as? String)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertTrue(saved.label.contains((path as NSString).lastPathComponent), "label: \(saved.label)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "nothing at \(path)")
        XCTAssertTrue(element("simulator-toast-reveal").exists, "a saved file offers Reveal")
    }
}

private extension XCUIElement {
    func waitFor(_ predicate: NSPredicate, timeout: TimeInterval) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: self)], timeout: timeout) == .completed
    }

    func waitForLabel(containing text: String, timeout: TimeInterval) -> Bool {
        waitFor(NSPredicate(format: "label CONTAINS %@", text), timeout: timeout)
    }

    /// A static text's string is its `value` on macOS, a control's often its `label`: either matches.
    func waitForText(containing text: String, timeout: TimeInterval) -> Bool {
        waitFor(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text), timeout: timeout)
    }

    func waitForText(equalTo text: String, timeout: TimeInterval) -> Bool {
        waitFor(NSPredicate(format: "value == %@ OR label == %@", text, text), timeout: timeout)
    }

    func waitForEnabled(timeout: TimeInterval) -> Bool {
        waitFor(NSPredicate(format: "enabled == true"), timeout: timeout)
    }
}
