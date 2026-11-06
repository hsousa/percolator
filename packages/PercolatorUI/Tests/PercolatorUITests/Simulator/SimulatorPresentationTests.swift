import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite struct SimulatorPresentationTests {
    static func device(_ udid: String, _ state: SimulatorBootState, name: String = "iPhone") -> SimulatorDevice {
        SimulatorDevice(udid: udid, name: name, runtime: "iOS 27.0", state: state, isAvailable: true)
    }

    @Test(arguments: [
        (Double.nan, SimulatorToolbarLayout.compact), (0, .compact), (-1, .compact), (.infinity, .compact),
        (200, .compact), (229, .compact), (268, .compact), (359.9, .compact), (360, .wide), (764, .wide),
    ])
    func toolbarLayoutFollowsTheWidth(_ width: Double, _ expected: SimulatorToolbarLayout) {
        #expect(SimulatorToolbarLayout.make(width: width) == expected)
    }

    @Test func aDockedPanelTakesItsShareOfTheToolbarWidth() {
        #expect(SimulatorToolbarLayout.toolbarWidth(paneWidth: 764, docked: false, dockedWidth: 300) == 764)
        #expect(SimulatorToolbarLayout.toolbarWidth(paneWidth: 764, docked: true, dockedWidth: 300) == 463)
        // Docked starts at 640: its picture column (339) is still compact until the pane is 661 wide.
        #expect(SimulatorToolbarLayout.make(width: SimulatorToolbarLayout.toolbarWidth(paneWidth: 640, docked: true, dockedWidth: 300))
                == .compact)
        #expect(SimulatorToolbarLayout.make(width: SimulatorToolbarLayout.toolbarWidth(paneWidth: 661, docked: true, dockedWidth: 300))
                == .wide)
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
        #expect(SimulatorScreenshotFlow.canReveal(isLocalHost: true, saved: saved))
        #expect(!SimulatorScreenshotFlow.canReveal(isLocalHost: false, saved: saved))
        #expect(!SimulatorScreenshotFlow.canReveal(isLocalHost: true, saved: nil))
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
}
