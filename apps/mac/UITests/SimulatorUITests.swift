import AppKit
import PercolatorProtocol
import XCTest

/// The simulator tab (#290) against `FakeSimulator`'s scripted `simctl` and worker (no Xcode simulator; VM lane).
final class SimulatorUITests: PercolatorUITestCase {
    override func makeDaemon() throws -> TestDaemon { try TestDaemon(simulators: true) }

    /// Add > Simulator opens a tab with no device in the side region (~229 pt on the VM's 1024 pt window); picking the
    /// booted device persists it in the daemon's tab record. In that narrow pane the compact toolbar stays inside the
    /// window: Home/Lock/Rotate sit in `simulator-overflow`, a screenshot's toast takes a click on its close button, and
    /// Controls opens as a sheet with the read-back appearance; a change round-trips through the fake simctl and the
    /// Accessibility section shows the worker's missing-helper reason. Moving the tab to Main re-attaches the device and
    /// shows the wide toolbar. Shut Down then Erase asks first (Cancel erases nothing; Erase again then Erase in the alert
    /// erases). Closing the tab drops the record.
    func testASimulatorTabPicksADeviceAndChangesAppearance() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-simulator").waitForExistence(timeout: 5), "the Add menu didn't open")
        element("add-simulator").click()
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

        let home = seed.home.id
        let tab = try await daemon.poll("the tab record names the booted device", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs?.first { $0.udid == FakeSimulator.booted }
        }
        XCTAssertTrue(deviceButton.waitForLabel(containing: "iPhone 17 Pro", timeout: 10), "label: \(deviceButton.label)")
        XCTAssertTrue(element("simulator-no-picture").waitForExistence(timeout: 10), "the fake worker has no framebuffer")
        let surface = element("simulator-surface")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(surface.frame.width, 300, "the tab is expected in the narrow side region: \(surface.frame)")
        assertInside(surface.frame, window, "the surface runs past the window")
        for id in ["simulator-device-button", "simulator-overflow", "simulator-screenshot", "simulator-controls"] {
            XCTAssertTrue(element(id).waitForExistence(timeout: 5), "\(id) missing from the compact toolbar")
            assertInside(element(id).frame, surface.frame, "\(id) runs past the pane")
        }

        // Compact toolbar: Home and Rotate from the overflow menu (enabled by the attached hid/rotation worker).
        for (item, title) in [("simulator-home", "Home"), ("simulator-rotate", "Rotate")] {
            let overflow = element("simulator-overflow")
            XCTAssertTrue(overflow.waitForEnabled(timeout: 10))
            overflow.click()
            let byID = element(item)
            let menuItem = byID.waitForExistence(timeout: 5) ? byID : app.menuItems[title]
            XCTAssertTrue(menuItem.waitForEnabled(timeout: 10), "\(title) in the overflow menu is disabled")
            menuItem.click()
            waitUntilGone(item, timeout: 5)
        }
        XCTAssertFalse(app.sheets.buttons["OK"].exists, "a toolbar action showed an error alert")

        // Screenshot: the toast takes clicks inside the narrow pane.
        element("simulator-screenshot").click()
        XCTAssertTrue(element("simulator-toast").waitForExistence(timeout: 10), "a screenshot shows its toast")
        XCTAssertTrue(element("simulator-toast-save").exists)
        XCTAssertFalse(element("simulator-toast-reveal").exists, "nothing saved yet: no Reveal")
        assertInside(element("simulator-toast-close").frame, surface.frame, "the toast's close button runs past the pane")
        element("simulator-toast-close").click()
        waitUntilGone("simulator-toast", timeout: 5)

        // Controls: a sheet in the narrow pane; read-back, a change through simctl, the worker's AX reason.
        let controls = element("simulator-controls")
        controls.click()
        XCTAssertTrue(controls.waitForText(equalTo: "shown", timeout: 5), "Controls: \(String(describing: controls.value))")
        XCTAssertTrue(element("simulator-controls-panel").waitForExistence(timeout: 5))
        XCTAssertTrue(element("simulator-controls-sheet").exists, "a narrow pane shows the controls as a sheet")
        assertInside(element("simulator-controls-sheet").frame, surface.frame, "the controls sheet runs past the pane")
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
        assertInside(element("simulator-controls-close").frame, surface.frame, "Close Controls runs past the pane")
        element("simulator-controls-close").click()
        waitUntilGone("simulator-controls-panel")

        // Move to Main: the move makes a new view, so the device detaches and attaches again; the wider pane shows the
        // wide toolbar (Home in the bar, no overflow menu).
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
        XCTAssertFalse(element("simulator-overflow").exists, "the wide toolbar has no overflow menu")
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
        element("tab-close-simulator:\(tab.id)").click()
        _ = try await daemon.poll("the tab record is gone", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs == nil ? true : nil
        }
        waitUntilGone("simulator-surface")
    }

    /// Host keyboard forwarding (#348). The fake worker advertises `framebuffer` + `keyboard` (`enableFakeFramebuffer`: a
    /// ring that does not exist, so the picture is black but the input layer is mounted). Nothing is focused until the
    /// picture is clicked (`simulator-keyboard-focus` absent, then present); typed text and Return reach the worker's
    /// `text` op in order (one call per key event, text before the key), and Cmd+V sends the pasteboard's ASCII text.
    func testTypingAndPastingIntoTheFocusedSimulatorPicture() async throws {
        try daemon.enableFakeFramebuffer(FakeSimulator.booted)
        _ = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-simulator").waitForExistence(timeout: 5))
        element("add-simulator").click()
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.booted)").click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10) || element("simulator-overflow").waitForEnabled(timeout: 10),
                      "the device attached")
        XCTAssertFalse(element("simulator-no-picture").exists, "the fake worker advertises a framebuffer")
        XCTAssertFalse(element("simulator-keyboard-focus").exists, "nothing is focused before a click")

        element("simulator-surface").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).click()
        XCTAssertTrue(element("simulator-keyboard-focus").waitForExistence(timeout: 5), "a click on the picture focuses it")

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

    /// The fake worker's `text` calls so far: one `T:<text>|K:<keys>` line each.
    private func recordedTextCalls() throws -> [(text: String, keys: String)] {
        guard let raw = try daemon.fakeSimulatorValue(FakeSimulator.booted, "text") else { return [] }
        return raw.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            guard line.hasPrefix("T:"), let bar = line.range(of: "|K:") else { return nil }
            return (String(line[line.index(line.startIndex, offsetBy: 2)..<bar.lowerBound]), String(line[bar.upperBound...]))
        }
    }

    /// A foldable device offers Pose, a single-screen one does not. In the narrow side region (compact toolbar) Pose is a
    /// submenu of `simulator-overflow`: Closed reaches the fake worker, which records the last angle. In Main (wide) the
    /// Pose popover's buttons only send: the readout (`simulator-pose-readout`) moves only when the daemon reports the new
    /// hinge (Half Open = 90°, a value no earlier step showed), then Open. Picking the single-screen device drops Pose.
    /// The fake worker has no framebuffer, so the screen swap itself is covered by the worker's own tests.
    func testAFoldableSimulatorOffersPoseAndFolds() async throws {
        let seed = try await daemon.seed(projectName: "demo", sessions: ["main"])
        launchApp()
        selectHome(timeout: 20)
        XCTAssertTrue(element("workspace").waitForExistence(timeout: 5))
        element("toolbar-add").click()
        XCTAssertTrue(element("add-simulator").waitForExistence(timeout: 5))
        element("add-simulator").click()
        XCTAssertTrue(element("simulator-surface").waitForExistence(timeout: 10))
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.duo)").click()

        // Side region = compact: Pose > Closed from the overflow menu. Submenu items (Toggles) read `menuAction:`, not
        // their ids (apps/mac AGENTS.md, Sort menu): take them by title.
        let overflow = element("simulator-overflow")
        XCTAssertTrue(overflow.waitForEnabled(timeout: 10), "the side region shows the compact toolbar")
        overflow.click()
        let poseByID = element("simulator-pose")
        let poseItem = poseByID.waitForExistence(timeout: 5) ? poseByID : app.menuItems["Pose"]
        XCTAssertTrue(poseItem.waitForEnabled(timeout: 10), "Pose in the overflow menu is disabled")
        poseItem.hover()
        let closedItem = app.menuItems["Closed"]
        if !closedItem.waitForExistence(timeout: 3) { poseItem.click() }
        XCTAssertTrue(closedItem.waitForExistence(timeout: 5), "the Pose submenu lists Closed")
        closedItem.click()
        _ = try await daemon.poll("the fake worker received the compact fold", timeout: .seconds(10)) {
            (try? self.daemon.fakeSimulatorValue(FakeSimulator.duo, "fold")) == "0.000" ? true : nil
        }

        // Move to Main (wide toolbar): the Pose button.
        let home = seed.home.id
        let tab = try await daemon.poll("the tab record names the Duo", timeout: .seconds(10)) {
            try await self.daemon.sessions().first { $0.id == home }?.simulatorTabs?.first { $0.udid == FakeSimulator.duo }
        }
        element("tab-simulator:\(tab.id)").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).rightClick()
        let moveByID = element("tab-move-main")
        let moveToMain = moveByID.waitForExistence(timeout: 5) ? moveByID : app.menuItems["Move to Main"]
        XCTAssertTrue(moveToMain.waitForExistence(timeout: 5))
        moveToMain.click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "wide toolbar")
        let pose = element("simulator-pose")
        XCTAssertTrue(pose.waitForEnabled(timeout: 10), "the Duo offers Pose")
        pose.click()
        XCTAssertTrue(element("simulator-pose-closed").waitForExistence(timeout: 5))
        XCTAssertTrue(element("simulator-pose-open").exists && element("simulator-pose-slider").exists)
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

        // The single-screen device has no Pose.
        app.typeKey(.escape, modifierFlags: [])
        waitUntilGone("simulator-pose-readout", timeout: 5)
        element("simulator-device-button").click()
        XCTAssertTrue(element("simulator-picker").waitForExistence(timeout: 5))
        element("simulator-picker-device-\(FakeSimulator.booted)").click()
        XCTAssertTrue(element("simulator-home").waitForEnabled(timeout: 10), "the single-screen device attached")
        waitUntilGone("simulator-pose", timeout: 10)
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
