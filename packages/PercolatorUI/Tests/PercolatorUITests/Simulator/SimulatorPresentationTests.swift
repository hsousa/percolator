import AppKit
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SimulatorPresentationTests {
    static func device(_ udid: String, _ state: SimulatorBootState, name: String = "iPhone") -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: name, runtime: "iOS 27.0", state: state, isAvailable: true)
    }

    @Test(arguments: [
        (Double.nan, SimulatorToolbarLayout.compact), (0, .compact), (-1, .compact), (.infinity, .compact),
        (-Double.infinity, .compact), (200, .compact), (229, .compact), (268, .compact), (359.9, .compact),
        (360, .wide), (764, .wide),
    ])
    func toolbarLayoutFollowsTheWidth(_ width: Double, _ expected: SimulatorToolbarLayout) {
        #expect(SimulatorToolbarLayout.make(width: width) == expected)
    }

    @Test(arguments: [
        (Double.nan, true, SimulatorBottomBarLayout.compact), (.infinity, true, .compact), (-Double.infinity, true, .compact),
        (0, true, .compact), (-1, true, .compact), (229, true, .compact), (400, true, .compact),
        (599.9, true, .compact), (600, true, .wide), (764, true, .wide),
        (Double.nan, false, .compact), (.infinity, false, .compact), (0, false, .compact), (-1, false, .compact),
        (360, false, .compact), (599.9, false, .compact), (600, false, .compact), (764, false, .compact),
        (10_000, false, .compact),
    ])
    func theBottomBarGoesWideOnlyOnAWideFoldable(_ width: Double, _ foldable: Bool, _ expected: SimulatorBottomBarLayout) {
        #expect(SimulatorBottomBarLayout.make(width: width, foldable: foldable) == expected)
    }

    @Test func thePoseSymbolsExistAndAreDistinct() {
        let names = SimulatorPose.allCases.map(\.systemImage)
        #expect(Set(names).count == SimulatorPose.allCases.count)
        for name in names {
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
        }
    }

    @Test func aDockedPanelTakesItsShareOfTheToolbarWidth() {
        #expect(SimulatorToolbarLayout.toolbarWidth(paneWidth: 764, docked: false, dockedWidth: 300) == 764)
        #expect(SimulatorToolbarLayout.toolbarWidth(paneWidth: 764, docked: true, dockedWidth: 300) == 463)
        // Docked starts at 640: its picture column (339) is still compact until the pane is 661 wide.
        func layout(_ pane: Double) -> SimulatorToolbarLayout {
            .make(width: SimulatorToolbarLayout.toolbarWidth(paneWidth: pane, docked: true, dockedWidth: 300))
        }
        #expect(layout(640) == .compact && layout(660) == .compact)
        #expect(layout(661) == .wide)
    }

    @Test func pickerGroupsBootedFirstAndGatesShutDownAndErase() {
        let devices = [Self.device("A", .shutdown), Self.device("B", .booted), Self.device("C", .booting), Self.device("D", .shuttingDown)]
        let booted = SimulatorPickerSections.make(devices: devices, current: "B")
        #expect(booted.booted.map(\.udid) == ["B", "C"])
        #expect(booted.available.map(\.udid) == ["A", "D"])
        #expect(booted.canShutDown && !booted.canErase)
        let booting = SimulatorPickerSections.make(devices: devices, current: "C")
        #expect(booting.canShutDown && !booting.canErase)
        let off = SimulatorPickerSections.make(devices: devices, current: "A")
        #expect(!off.canShutDown && off.canErase)
        let stopping = SimulatorPickerSections.make(devices: devices, current: "D")
        #expect(!stopping.canShutDown && !stopping.canErase)
        let none = SimulatorPickerSections.make(devices: devices, current: nil)
        #expect(!none.canShutDown && !none.canErase)
        let unlisted = SimulatorPickerSections.make(devices: devices, current: "Z")
        #expect(!unlisted.canShutDown && !unlisted.canErase)
        #expect(SimulatorPickerSections.pick(Self.device("A", .shutdown)) == .bootAndSelect("A"))
        #expect(SimulatorPickerSections.pick(Self.device("D", .shuttingDown)) == .bootAndSelect("D"))
        #expect(SimulatorPickerSections.pick(Self.device("B", .booted)) == .select("B"))
        #expect(SimulatorPickerSections.pick(Self.device("C", .booting)) == .select("C"))
    }

    @Test func ownedDevicesComeFirstInListOrderAndLeaveTheOtherSections() {
        func owned(_ udid: String, _ state: SimulatorBootState) -> SimulatorDevice {
            var device = Self.device(udid, state)
            device.ownedBySession = true
            return device
        }
        let devices = [Self.device("A", .shutdown), owned("B", .shutdown), Self.device("C", .booted), owned("D", .booted),
                       Self.device("E", .booting), Self.device("F", .shutdown)]
        let sections = SimulatorPickerSections.make(devices: devices, current: "D")
        #expect(sections.session.map(\.udid) == ["B", "D"])
        #expect(sections.booted.map(\.udid) == ["C", "E"])
        #expect(sections.available.map(\.udid) == ["A", "F"])
        #expect(sections.canShutDown)
        #expect(!sections.canErase)
        #expect(SimulatorPickerSections.make(devices: devices, current: "B").canErase)
    }

    @Test func withoutOwnedDevicesThereIsNoSessionSection() {
        var notOwned = Self.device("A", .booted)
        notOwned.ownedBySession = false
        let sections = SimulatorPickerSections.make(devices: [notOwned, Self.device("B", .shutdown)], current: nil)
        #expect(sections.session.isEmpty)
        #expect(sections.booted.map(\.udid) == ["A"])
        #expect(sections.available.map(\.udid) == ["B"])
    }

    /// #1477: a failed daemon list reaches the picker (shown instead of "No iOS simulators" when nothing is listed).
    @Test func aListProblemReachesThePicker() {
        let empty = SimulatorPickerSections.make(devices: [], current: "A", listProblem: "stuck")
        #expect(empty.isEmpty)
        #expect(empty.listProblem == "stuck")
        let listed = SimulatorPickerSections.make(devices: [Self.device("B", .shutdown)], current: nil)
        #expect(!listed.isEmpty)
        #expect(listed.listProblem == nil)
        let model = SimulatorSurfaceModel.make(phase: .live, udid: "A", devices: [], deviceState: nil, attachment: nil,
                                               attachError: nil, mode: .waiting, decode: .ok, listProblem: "stuck")
        #expect(model.sections.listProblem == "stuck")
    }

    /// #1319: a device xcslot named drops `ptr-<project>-<checkout>-`; speech and the tooltip keep the whole name.
    @Test func aPercolatorDeviceShowsJustTheDeviceAndItsProjectBeside() {
        var device = Self.device("A", .booted, name: "ptr-table-for-four-ptr-01-iPhone Duo")
        device.checkout = "ptr-01"
        device.project = "Table For Four"
        let label = SimulatorDeviceLabel.make(device, hasUDID: true)
        #expect(label.title == "iPhone Duo" && label.subtitle == "iOS 27.0")
        #expect(SimulatorToolbar.fullName(label) == "ptr-table-for-four-ptr-01-iPhone Duo, iOS 27.0")
        #expect(SimulatorToolbar.deviceAccessibilityLabel(label) == "Device: ptr-table-for-four-ptr-01-iPhone Duo, iOS 27.0")
        let row = SimulatorDeviceRow(device)
        #expect(row.title == "iPhone Duo" && row.context == "ptr-01 · Table For Four" && row.runtime == "iOS 27.0")
        var named = device
        named.sessionName = "Fix picker"
        #expect(SimulatorDeviceRow(named).context == "Fix picker · Table For Four")
        named.sessionName = "  "
        #expect(SimulatorDeviceRow(named).context == "ptr-01 · Table For Four")
        var own = device
        own.ownedBySession = true
        #expect(SimulatorDeviceRow(own).context == nil)
        #expect(SimulatorDevicePicker.rowLabel(device) == "ptr-table-for-four-ptr-01-iPhone Duo, iOS 27.0, ptr-01, Table For Four")
    }

    @Test func aDeviceWithoutACheckoutKeepsItsWholeNameAndNoProject() {
        let device = Self.device("A", .booted, name: "ptr-table-for-four-ptr-01-iPhone Duo")
        #expect(SimulatorDeviceLabel.make(device, hasUDID: true).title == "ptr-table-for-four-ptr-01-iPhone Duo")
        let row = SimulatorDeviceRow(device)
        #expect(row.title == device.name && row.context == nil)
    }

    @Test func theDeviceButtonNamesTheDeviceOrSaysWhy() {
        #expect(SimulatorDeviceLabel.make(Self.device("A", .booted, name: "iPhone 17 Pro"), hasUDID: true)
                == SimulatorDeviceLabel(title: "iPhone 17 Pro", subtitle: "iOS 27.0"))
        #expect(SimulatorDeviceLabel.make(nil, hasUDID: false) == SimulatorDeviceLabel(title: "Choose Simulator", subtitle: nil))
        #expect(SimulatorDeviceLabel.make(nil, hasUDID: true) == SimulatorDeviceLabel(title: "Unavailable Simulator", subtitle: nil))
    }

    @Test func toolbarButtonsFollowBootStateWorkerAndCapabilities() {
        let state = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["hid"])
        let live = SimulatorToolbarState.make(device: Self.device("A", .booted), state: state, attached: true)
        #expect(live == SimulatorToolbarState(home: true, lock: true, rotate: false, screenshot: true, controls: true))
        let rotating = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["hid", "rotation"])
        #expect(SimulatorToolbarState.make(device: Self.device("A", .booted), state: rotating, attached: true)
                == SimulatorToolbarState(home: true, lock: true, rotate: true, screenshot: true, controls: true))
        #expect(SimulatorToolbarState.make(device: Self.device("A", .booted), state: rotating, attached: false)
                == SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: true, controls: true))
        #expect(SimulatorToolbarState.make(device: Self.device("A", .shutdown), state: state, attached: true)
                == SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: false, controls: false))
        #expect(SimulatorToolbarState.make(device: Self.device("A", .booting), state: state, attached: true)
                == SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: false, controls: false))
        #expect(SimulatorToolbarState.make(device: nil, state: nil, attached: false)
                == SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: false, controls: false))
    }

    /// #1612: the speaker shows only while a test run that mutes holds the booted device, whatever the worker does.
    @Test func theSpeakerFollowsTheReportedSound() {
        func shown(_ sound: SimulatorSound?, boot: SimulatorBootState = .booted, status: SimulatorWorkerStatus = .running) -> SimulatorSound? {
            var state = SimulatorDeviceState(udid: "A", status: status)
            state.sound = sound
            return SimulatorToolbarState.make(device: Self.device("A", boot), state: state, attached: true).sound
        }
        #expect(shown(.muted) == .muted && shown(.on, status: .fused) == .on)
        #expect(shown(nil) == nil && shown(.muted, boot: .shutdown) == nil)
        let muted = SimulatorSoundButton(sound: .muted), on = SimulatorSoundButton(sound: .on)
        #expect(muted.turnsOn && !on.turnsOn)
        #expect(muted.systemImage != on.systemImage && muted.title != on.title && muted.help != on.help)
    }

    /// Only an iPad's worker offers `pointer` (#1544); it needs the running, attached worker like every input.
    @Test func thePointerButtonFollowsItsCapability() {
        func offered(_ capabilities: [String], status: SimulatorWorkerStatus = .running, attached: Bool = true) -> Bool {
            let state = SimulatorDeviceState(udid: "A", status: status, capabilities: capabilities)
            return SimulatorToolbarState.make(device: Self.device("A", .booted), state: state, attached: attached).pointer
        }
        #expect(offered(["hid", "pointer"]))
        #expect(!offered(["hid"]))
        #expect(!offered(["hid", "pointer"], status: .fused))
        #expect(!offered(["hid", "pointer"], attached: false))
    }

    /// Edge path: a fused (or restarting) worker keeps the toolbar, with screenshot and controls still usable.
    @Test(arguments: [SimulatorWorkerStatus.fused, .restarting, .stopped])
    func aWorkerNotRunningDisablesOnlyTheWorkerButtons(_ status: SimulatorWorkerStatus) {
        let state = SimulatorDeviceState(udid: "A", status: status, capabilities: ["hid", "rotation"])
        #expect(SimulatorToolbarState.make(device: Self.device("A", .booted), state: state, attached: true)
                == SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: true, controls: true))
    }

    @Test func controlsSectionsAreCapabilityGatedWithTheHelpersReason() {
        let withAX = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["axSettings", "hid"])
        #expect(SimulatorControlsModel.make(state: withAX).sections == [.display, .accessibility, .environment])
        let missing = SimulatorDeviceState(udid: "A", status: .running, axReason: "clang failed")
        #expect(SimulatorControlsModel.make(state: missing).sections == [.display, .accessibilityUnavailable(reason: "clang failed"), .environment])
        let silent = SimulatorDeviceState(udid: "A", status: .running, axReason: "  ")
        #expect(SimulatorControlsModel.make(state: silent).sections
                == [.display, .accessibilityUnavailable(reason: SimulatorControlsModel.defaultAXReason), .environment])
        #expect(SimulatorControlsModel.make(state: nil).sections
                == [.display, .accessibilityUnavailable(reason: SimulatorControlsModel.defaultAXReason), .environment])
    }

    /// The display section ends with the client-local device frame toggle (#351): its own id, no device setting; every
    /// other row keeps its id and setting. Every device state keeps the display section first.
    @Test func theDisplaySectionHasTheClientLocalFrameToggle() {
        #expect(SimulatorControlsModel.displayRows == [.appearance, .textSize, .increaseContrast, .deviceFrame])
        #expect(SimulatorControlsModel.DisplayRow.deviceFrame.identifier == "simulator-frame-toggle")
        #expect(SimulatorControlsModel.DisplayRow.deviceFrame.setting == nil)
        #expect(SimulatorControlsModel.displayRows.map(\.identifier) == [
            "simulator-control-appearance", "simulator-control-content-size", "simulator-control-increase-contrast",
            "simulator-frame-toggle",
        ])
        #expect(SimulatorControlsModel.displayRows.compactMap(\.setting) == [.appearance, .contentSize, .increaseContrast])
        for state in [nil, SimulatorDeviceState(udid: "A", status: .running, capabilities: ["axSettings"])] {
            #expect(SimulatorControlsModel.make(state: state).sections.first == .display)
        }
    }

    @Test func controlValues() {
        #expect(SimulatorControlsModel.isOn("on"))
        #expect(!SimulatorControlsModel.isOn("off"))
        #expect(!SimulatorControlsModel.isOn(nil))
        #expect(SimulatorControlsModel.value(true) == "on")
        #expect(SimulatorControlsModel.value(false) == "off")
        #expect(SimulatorControlsModel.contentSizes.first == "extra-small")
        #expect(SimulatorControlsModel.contentSizes.last == "accessibility-extra-extra-extra-large")
        #expect(SimulatorControlsModel.contentSizes.count == 12)
        #expect(Set(SimulatorControlsModel.contentSizes).count == 12)
        #expect(SimulatorControlsModel.colorFilters == ["none", "grayscale", "protanopia", "deuteranopia", "tritanopia"])
    }

    @Test func wideDocksNarrowSheets() {
        #expect(SimulatorControlsModel.presentation(width: 900) == .docked)
        #expect(SimulatorControlsModel.presentation(width: 640) == .docked)
        #expect(SimulatorControlsModel.presentation(width: 639.5) == .sheet)
        #expect(SimulatorControlsModel.presentation(width: 420) == .sheet)
        #expect(SimulatorControlsModel.presentation(width: .nan) == .sheet)
    }

    /// Edge path: hostile location text never reaches the daemon.
    @Test(arguments: [
        ("37.33, -122.03", "37.33,-122.03"), ("0,0", "0,0"), (" 90 , 180 ", "90,180"), ("-90,-180", "-90,-180"),
        ("91,0", nil), ("1,181", nil), ("abc", nil), ("1,2,3", nil), ("", nil), (",", nil), ("1,", nil),
        ("nan,0", nil), ("inf,0", nil), ("0x10,0", nil), ("1e1,0", nil), ("1;rm -rf,0", nil), ("1 2,3", nil),
        ("1,2\n3,4", nil), ("٣,٤", nil),
    ] as [(String, String?)])
    func locationsParseOnlyInRange(_ text: String, _ expected: String?) {
        #expect(SimulatorControlsModel.location(from: text) == expected)
    }

    @Test func overlayPriority() {
        let booted = Self.device("A", .booted)
        let fused = SimulatorDeviceState(udid: "A", status: .fused)
        let running = SimulatorDeviceState(udid: "A", status: .running)
        #expect(SimulatorOverlay.make(phase: .unavailable("x"), device: booted, deviceState: fused, mode: .waiting, decode: .ok) == .unavailable("x"))
        #expect(SimulatorOverlay.make(phase: .live, device: booted, deviceState: fused, mode: .ring(name: "/r", generation: 1), decode: .failed) == .fused)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .shutdown), deviceState: running, mode: .noPicture, decode: .ok) == .notBooted)
        #expect(SimulatorOverlay.make(phase: .live, device: booted, deviceState: running, mode: .lane(streamID: 1), decode: .failed) == .decodeFailed)
        #expect(SimulatorOverlay.make(phase: .live, device: booted, deviceState: running, mode: .lane(streamID: 1), decode: .elsewhere) == .elsewhere)
        #expect(SimulatorOverlay.make(phase: .reconnecting, device: booted, deviceState: running, mode: .waiting, decode: .ok) == .connecting)
        #expect(SimulatorOverlay.make(phase: .live, device: booted, deviceState: running, mode: .noPicture, decode: .ok) == .noPicture)
        #expect(SimulatorOverlay.make(phase: .live, device: booted, deviceState: running, mode: .ring(name: "/r", generation: 1), decode: .ok) == .none)
    }

    /// Edge path: a fused worker shows Recover over the picture even on a shut-down device, and over a decode failure.
    @Test func fusedOutranksEverythingButUnavailable() {
        let fused = SimulatorDeviceState(udid: "A", status: .fused)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .shutdown), deviceState: fused, mode: .noPicture, decode: .ok) == .fused)
        #expect(SimulatorOverlay.make(phase: .reconnecting, device: Self.device("A", .booted), deviceState: fused, mode: .waiting, decode: .ok) == .fused)
    }

    /// An attach refusal offers Recover (keyed off `attachError`, never `attachment == nil`), unless the device is off.
    @Test func anAttachRefusalOffersRecover() {
        let running = SimulatorDeviceState(udid: "A", status: .running)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: running, mode: .waiting,
                                      decode: .ok, attachError: "worker fuse") == .attachFailed("worker fuse"))
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .shutdown), deviceState: running, mode: .waiting,
                                      decode: .ok, attachError: "worker fuse") == .notBooted)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: running,
                                      mode: .ring(name: "/r", generation: 2), decode: .ok, attachError: nil) == .none)
    }

    /// Edge path: retry exhaustion (`.failed`) offers Retry whatever the mode, `.waiting` with an attachment included.
    @Test(arguments: [SimulatorStream.Mode.waiting, .noPicture, .lane(streamID: 3), .ring(name: "/r", generation: 1)])
    func retryExhaustionSurfacesAsDecodeFailed(_ mode: SimulatorStream.Mode) {
        let running = SimulatorDeviceState(udid: "A", status: .running)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: running, mode: mode, decode: .failed)
                == .decodeFailed)
    }

    /// Edge path: superseded by another view of this connection → "showing elsewhere", over a waiting picture too.
    @Test func supersededShowsElsewhere() {
        let running = SimulatorDeviceState(udid: "A", status: .running)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: running, mode: .waiting, decode: .elsewhere)
                == .elsewhere)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: running,
                                      mode: .lane(streamID: 1), decode: .retryingH264) == .none)
    }

    @Test func connectingWhileLoadingOrWithoutADevice() {
        #expect(SimulatorOverlay.make(phase: .loading, device: nil, deviceState: nil, mode: .waiting, decode: .ok) == .connecting)
        #expect(SimulatorOverlay.make(phase: .live, device: Self.device("A", .booted), deviceState: nil, mode: .waiting, decode: .ok) == .connecting)
        #expect(SimulatorOverlay.make(phase: .live, device: nil, deviceState: nil, mode: .waiting, decode: .ok) == .notBooted)
    }

    @Test func screenshotFlowRules() {
        #expect(SimulatorScreenshotFlow.trigger(optionDown: true) == .saveToFile)
        #expect(SimulatorScreenshotFlow.trigger(optionDown: false) == .copyAndToast)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        #expect(SimulatorScreenshotFlow.fileName(at: Date(timeIntervalSince1970: 0), calendar: calendar) == "Simulator 1970-01-01 at 00.00.00.png")
        // 1_793_000_000 s = 20752 days + 27200 s → 2026-10-26 07:33:20 UTC; the .9 s fraction is dropped, never rounded up.
        #expect(SimulatorScreenshotFlow.fileName(at: Date(timeIntervalSince1970: 1_793_000_000.9), calendar: calendar)
                == "Simulator 2026-10-26 at 07.33.20.png")
        let saved = URL(fileURLWithPath: "/tmp/x.png")
        #expect(SimulatorScreenshotFlow.canReveal(saved: saved), "the file is on this Mac, whichever host captured it")
        #expect(!SimulatorScreenshotFlow.canReveal(saved: nil))
    }

    /// The toast's confirmation (#392) names the file and its folder.
    @Test func theSavedConfirmationNamesTheFileAndItsFolder() {
        #expect(SimulatorScreenshotFlow.savedText(URL(filePath: "/Users/me/Desktop/Simulator 1.png"))
                == "Saved “Simulator 1.png” to Desktop")
        let tmp = FileManager.default.temporaryDirectory.appending(path: "shot.png")
        let folder = FileManager.default.displayName(atPath: tmp.deletingLastPathComponent().path)
        #expect(SimulatorScreenshotFlow.savedText(tmp) == "Saved “shot.png” to \(folder)")
    }

    @MainActor @Test func aToastWithAFullCaptureStartsOnTheInlineImage() {
        let model = SimulatorScreenshotToastModel()
        let capture = SimulatorFullCapture(id: "c1", size: 10, path: "/tmp/c1.png")
        model.show(png: Data([1]), full: capture)
        #expect(model.toast?.full == capture)
        #expect(model.toast?.useFull == false)
        #expect(model.toast?.fullState == .idle)
        #expect(model.toast?.fullPNG == nil)
        #expect(model.toast?.savePNG == Data([1]))
    }

    @MainActor @Test func savePNGFollowsTheToggleOnlyOnceTheFullBytesLoaded() {
        let model = SimulatorScreenshotToastModel()
        model.show(png: Data([1]), full: SimulatorFullCapture(id: "c", size: 3, path: "/p"))
        model.update { $0.useFull = true } // toggled on, bytes not here yet: inline
        #expect(model.toast?.savePNG == Data([1]))
        model.update { $0.fullPNG = Data([9, 9, 9]) }
        #expect(model.toast?.savePNG == Data([9, 9, 9]))
        #expect(model.toast?.png == Data([1]), "the thumbnail keeps decoding the inline bytes")
        model.update { $0.useFull = false }
        #expect(model.toast?.savePNG == Data([1]))
    }

    @MainActor @Test func aNewToastDropsEveryFullResolutionState() {
        let model = SimulatorScreenshotToastModel()
        model.show(png: Data([1]), full: SimulatorFullCapture(id: "c", size: 3, path: "/p"))
        let first = model.toast?.id
        model.update { $0.fullPNG = Data([9]); $0.useFull = true; $0.fullState = .failed("x") }
        model.show(png: Data([2]))
        #expect(model.toast?.id != first)
        #expect(model.toast?.full == nil)
        #expect(model.toast?.fullPNG == nil)
        #expect(model.toast?.useFull == false)
        #expect(model.toast?.fullState == .idle)
        #expect(model.toast?.savePNG == Data([2]))
    }

    @MainActor @Test func aNewScreenshotReplacesTheToast() {
        let model = SimulatorScreenshotToastModel()
        #expect(model.toast == nil)
        model.update { $0.attach = .attaching } // no toast: nothing to change
        #expect(model.toast == nil)
        model.show(png: Data([1]))
        let first = model.toast?.id
        model.update { $0.attach = .attaching }
        #expect(model.toast?.attach == .attaching)
        model.update { $0.savedURL = URL(fileURLWithPath: "/tmp/x.png") }
        model.show(png: Data([2]))
        #expect(model.toast?.id != first)
        #expect(model.toast?.attach == .idle)
        #expect(model.toast?.savedURL == nil)
        #expect(model.toast?.png == Data([2]))
        model.dismiss()
        #expect(model.toast == nil)
    }

    @Test func simulatorTabsAreTitledAndCloseWithoutAsking() {
        let host = HostID(rawValue: "h")
        let tab = SimulatorTabID(host: host, local: "t")
        let session = Session(id: SessionID(host: host, local: "s"), projectID: ProjectID(host: host, local: "p"), name: "n", workspace: .root,
                              status: .idle, agents: [], createdAt: .distantPast, lastActivityAt: .distantPast, simulatorTabs: [SimulatorTab(id: tab)])
        let presentation = TabPresentation(surface: .simulator(tab), session: session)
        #expect(presentation.title == "Simulator")
        #expect(presentation.symbol == "iphone")
        #expect(!presentation.isExited)
        #expect(TabCloseConfirmation(closing: .simulator(tab), in: session) == nil)
        // Edge path: the tab's record is gone (closed elsewhere); the strip still names it.
        var gone = session
        gone.simulatorTabs = nil
        let orphan = TabPresentation(surface: .simulator(tab), session: gone)
        #expect(orphan.title == "Simulator")
        #expect(orphan.symbol == "iphone")
    }

    // MARK: Pose (#293)

    @Test func theToolbarHidesPoseUnlessTheDeviceIsFoldable() {
        let device = Self.device("A", .booted)
        for foldable in [nil, false] as [Bool?] {
            let state = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["hid", "rotation", "fold"], foldable: foldable)
            #expect(SimulatorToolbarState.make(device: device, state: state, attached: true).foldable == false)
        }
        let old = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["hid", "rotation"])
        #expect(SimulatorToolbarState.make(device: device, state: old, attached: true).foldable == false)
    }

    @Test func poseNeedsTheFoldCapabilityARunningWorkerAndAnAttachment() {
        let device = Self.device("A", .booted)
        let duo = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["fold", "hid"], foldable: true, hinge: 90)
        let live = SimulatorToolbarState.make(device: device, state: duo, attached: true)
        #expect(live.foldable && live.pose && live.hinge == 90)
        #expect(!SimulatorToolbarState.make(device: device, state: duo, attached: false).pose)
        var fused = duo; fused.status = .fused
        #expect(SimulatorToolbarState.make(device: device, state: fused, attached: true).foldable)
        #expect(!SimulatorToolbarState.make(device: device, state: fused, attached: true).pose)
        var noCapability = duo; noCapability.capabilities = ["hid"]
        #expect(!SimulatorToolbarState.make(device: device, state: noCapability, attached: true).pose)
        #expect(!SimulatorToolbarState.make(device: Self.device("A", .shutdown), state: duo, attached: true).pose)
    }

    @Test func aSingleScreenToolbarStateIsUnchanged() {
        let state = SimulatorDeviceState(udid: "A", status: .running, capabilities: ["hid", "rotation"])
        let toolbar = SimulatorToolbarState.make(device: Self.device("A", .booted), state: state, attached: true)
        #expect(toolbar == SimulatorToolbarState(home: true, lock: true, rotate: true, screenshot: true, controls: true))
    }

    @Test func posesHaveTheirAnglesAndIdentifiers() {
        #expect(SimulatorPose.allCases.map(\.angle) == [0, 90, 180])
        #expect(SimulatorPose.allCases.map(\.identifier) == ["simulator-pose-closed", "simulator-pose-half", "simulator-pose-open"])
    }

    @Test(arguments: [(nil as Double?, nil as SimulatorPose?), (0.5, .closed), (89, .half), (91, .half), (179.5, .open), (45, nil), (.nan, nil)])
    func theNearestPoseIsWithinOneDegree(hinge: Double?, expected: SimulatorPose?) {
        #expect(SimulatorPose.nearest(hinge: hinge) == expected)
    }

    @Test func clampKeepsTheSliderInRange() {
        #expect(SimulatorPose.clamp(-5) == 0 && SimulatorPose.clamp(500) == 180 && SimulatorPose.clamp(.nan) == 180)
        #expect(SimulatorPose.clamp(.infinity) == 180 && SimulatorPose.clamp(-.infinity) == 0 && SimulatorPose.clamp(42) == 42)
        #expect(SimulatorPose.clamp(-0.0).sign == .plus)
    }

    @Test func theReadoutRoundsToWholeDegrees() {
        #expect(SimulatorPose.readout(90.4) == "90°" && SimulatorPose.readout(nil) == "–")
    }

    @Test func theSliderShowsTheHingeWithoutAGesture() {
        let slider = SimulatorPoseSlider()
        #expect(slider.displayed(hinge: 42) == 42)
        #expect(slider.displayed(hinge: nil) == 180, "unknown hinge reads open")
        #expect(slider.displayed(hinge: .nan) == 180)
        #expect(slider.displayed(hinge: 500) == 180 && slider.displayed(hinge: -3) == 0)
    }

    @Test func aDragShowsItsValueAndSendsOnceOnRelease() {
        var slider = SimulatorPoseSlider()
        slider.begin()
        let first = slider.change(30), second = slider.change(20)
        #expect(!first && !second, "a drag never schedules a send")
        #expect(slider.displayed(hinge: 180) == 20, "the drag's value wins over the hinge")
        let sent = slider.commit(), again = slider.commit()
        #expect(sent == 20)
        #expect(again == nil, "one send per gesture")
        #expect(slider.displayed(hinge: 180) == 180)
    }

    @Test func aRefusedFoldLeavesTheHingeSoTheSliderReturnsToIt() {
        var slider = SimulatorPoseSlider()
        slider.begin()
        _ = slider.change(0)
        let sent = slider.commit()
        #expect(sent == 0)
        // The daemon refused: the hinge stays 180, and so does the display.
        #expect(slider.displayed(hinge: 180) == 180)
        #expect(SimulatorPose.readout(slider.displayed(hinge: 180)) == "180°")
    }

    @Test func aKeyboardStepAsksForADebouncedSend() {
        var slider = SimulatorPoseSlider()
        let first = slider.change(179), second = slider.change(178)
        #expect(first && second, "no drag: the caller debounces")
        #expect(slider.displayed(hinge: 180) == 178, "steps build on the pending value")
        let sent = slider.commit()
        #expect(sent == 178)
        #expect(slider.displayed(hinge: 90) == 90)
    }

    @Test func aReleaseWithoutAChangeSendsNothingAndResetDrops() {
        var slider = SimulatorPoseSlider()
        slider.begin()
        let sent = slider.commit()
        #expect(sent == nil)
        _ = slider.change(.nan)
        #expect(slider.pending == 180, "NaN clamps")
        slider.reset()
        #expect(slider == SimulatorPoseSlider())
    }
}
