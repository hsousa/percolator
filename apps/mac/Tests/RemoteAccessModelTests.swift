import Foundation
import PercolatorClient
import PercolatorProtocol
import Synchronization
import Testing
@testable import Percolator_Dev

private enum R {
    static let wifi = RemoteInterface(name: "en0", address: "192.168.1.20", label: "Wi-Fi", kind: .wifi)
    static let tailscale = RemoteInterface(name: "utun4", address: "100.64.0.2", label: "Tailscale", kind: .tailscale)
    static let lo = RemoteInterface(name: "lo0", address: "127.0.0.1", label: "Loopback", kind: .loopback)
    static let lo6 = RemoteInterface(name: "lo0", address: "::1", label: "Loopback", kind: .other)
    static let key = Data((0..<32).map { UInt8($0 * 7 + 1) })

    static func status(
        enabled: Bool = true, listening: [String] = ["127.0.0.1:7420"], connections: Int = 0, bind: [String]? = ["127.0.0.1"],
        failures: [String: String]? = nil, invitation: Invitation? = nil, failure: String? = nil, hostKey: String? = nil
    ) -> RemoteStatus {
        RemoteStatus(
            enabled: enabled, listening: listening, failure: failure, connections: connections, invitation: invitation,
            invitationOnly: false, bind: bind, port: 7420, bindFailures: failures, hostKey: hostKey
        )
    }
}

@Suite(.timeLimit(.minutes(1))) struct RemoteAccessModelTests {
    // MARK: Lockout confirmation

    @Test(arguments: [RemoteAccessModel.Change.disable, .port, .address, .invitationOnly])
    func lockoutEditsOnARemoteHostNeedConfirmation(change: RemoteAccessModel.Change) {
        #expect(RemoteAccessModel.needsConfirmation(change, isRemoteHost: true))
        #expect(!RemoteAccessModel.needsConfirmation(change, isRemoteHost: false))
    }

    @Test func enablingNeverNeedsConfirmation() {
        #expect(!RemoteAccessModel.needsConfirmation(.enable, isRemoteHost: true))
        #expect(!RemoteAccessModel.needsConfirmation(.enable, isRemoteHost: false))
    }

    @Test func theWarningShowsOnlyOnARemoteHost() {
        #expect(!RemoteAccessModel.showsRemoteWarning(for: .local))
        #expect(RemoteAccessModel.showsRemoteWarning(for: .remote("studio")))
    }

    @Test func theConfirmationNamesTheChange() {
        for change in [RemoteAccessModel.Change.disable, .port, .address, .invitationOnly] {
            #expect(!RemoteAccessModel.confirmTitle(for: change).isEmpty)
            #expect(!RemoteAccessModel.confirmMessage(for: change, hostName: "Studio").isEmpty)
        }
        #expect(RemoteAccessModel.confirmMessage(for: .disable, hostName: "Studio").contains("Studio"))
    }

    @Test func aReadOnlyHostRefusesEdits() {
        #expect(RemoteAccessModel.canEdit(readOnly: false))
        #expect(!RemoteAccessModel.canEdit(readOnly: true))
    }

    // MARK: Status

    @Test func noStatusIsUnknownAndOffByDefault() {
        let model = RemoteAccessModel(status: nil)
        #expect(!model.isEnabled)
        #expect(!model.hasNetworkBind)
        #expect(model.header == RemoteAccessModel.Header(level: .unknown, text: RemoteAccessModel.unknownText))
        #expect(model.portText == "")
        #expect(model.connectionsText == nil)
        #expect(model.failureLines.isEmpty)
        #expect(model.addressOptions.map(\.id) == ["0.0.0.0"])
        #expect(model.selectedAddressID == nil)
    }

    @Test func offHasNoConnectionsLine() {
        let model = RemoteAccessModel(status: R.status(enabled: false, listening: [], connections: 3))
        #expect(model.header.level == .off)
        #expect(model.connectionsText == nil)
    }

    @Test func theStatusListsWhereItListensAndHowManyAreConnected() {
        let one = RemoteAccessModel(status: R.status(listening: ["192.168.1.20:7420"], connections: 1, bind: ["192.168.1.20"]))
        #expect(one.header.text == "Reachable at 192.168.1.20:7420")
        #expect(one.connectionsText == "1 device connected")
        let two = RemoteAccessModel(status: R.status(connections: 2))
        #expect(two.connectionsText == "2 devices connected")
        #expect(RemoteAccessModel(status: R.status(connections: 0)).connectionsText == nil)
    }

    @Test func bindFailuresAreListedPerAddressInOrder() {
        let model = RemoteAccessModel(status: R.status(failures: ["100.64.0.2": "Can't assign address", "10.0.0.5": "Address already in use"]))
        #expect(model.failureLines == ["10.0.0.5: Address already in use", "100.64.0.2: Can't assign address"])
        #expect(RemoteAccessModel(status: R.status(bind: ["10.0.0.5"], failure: "boom")).header.text == "boom")
    }

    @Test func theEncryptionLineShowsTheKeyOnlyWhenKnown() {
        let invitation = Invitation(id: "i", link: "l", urls: [], hostKey: R.key.base64URL, expiresAt: .distantFuture)
        // byte i is i*7+1: 0x01 0x08 ... 0xd3 0xda
        #expect(RemoteAccessModel(status: R.status(), hostKey: invitation.hostKey).encryptionText == "Encrypted end to end · key 0108…d3da")
        #expect(RemoteAccessModel(status: R.status(invitation: invitation)).encryptionText == "Encrypted end to end · key 0108…d3da")
        #expect(RemoteAccessModel(status: R.status()).encryptionText == "Encrypted end to end")
        #expect(RemoteAccessModel(status: nil, hostKey: "!!").encryptionText == "Encrypted end to end")
        #expect(RemoteAccessModel.fingerprint(hostKey: Data([1, 2, 3]).base64URL) == nil)
    }

    // MARK: Header (#964)

    @Test func offSaysNoDeviceCanConnect() {
        let model = RemoteAccessModel(status: R.status(enabled: false, listening: [], bind: ["192.168.1.20"]))
        #expect(model.header == RemoteAccessModel.Header(level: .off, text: RemoteAccessModel.offText))
    }

    @Test func listeningOnTheNetworkIsReachableAtItsAddresses() {
        let model = RemoteAccessModel(status: R.status(listening: ["192.168.1.20:7420"], bind: ["192.168.1.20"]))
        #expect(model.header == RemoteAccessModel.Header(level: .reachable, text: "Reachable at 192.168.1.20:7420"))
    }

    /// An older config (or another client) left the listener on loopback: on, yet no device can reach it.
    @Test(arguments: [["127.0.0.1"], ["::1"], ["localhost"], ["127.0.0.1", "::1"], [String]()])
    func onWithOnlyALoopbackBindIsAProblemAskingForAnAddress(bind: [String]) {
        let model = RemoteAccessModel(status: R.status(bind: bind), interfaces: [R.wifi])
        #expect(!model.hasNetworkBind)
        #expect(model.header == RemoteAccessModel.Header(
            level: .problem, text: RemoteAccessModel.unreachableText, detail: RemoteAccessModel.chooseAddressText
        ))
        #expect(model.selectedAddressID == nil)
        #expect(model.showsNetwork)
    }

    @Test func anyNonLoopbackBindIsTheNetwork() {
        #expect(RemoteAccessModel(status: R.status(bind: ["192.168.1.20"])).hasNetworkBind)
        #expect(RemoteAccessModel(status: R.status(bind: ["0.0.0.0"])).hasNetworkBind)
        #expect(RemoteAccessModel(status: R.status(bind: ["127.0.0.1", "192.168.1.20"])).hasNetworkBind)
        #expect(!RemoteAccessModel(status: R.status(bind: nil)).hasNetworkBind)
    }

    @Test func aFailureOrNoListenerIsAProblemWithTheNextStep() {
        let failed = RemoteAccessModel(status: R.status(listening: [], bind: ["192.168.1.20"], failure: "boom"))
        #expect(failed.header == RemoteAccessModel.Header(level: .problem, text: "boom", detail: RemoteAccessModel.checkAddressText))
        let bindFailed = RemoteAccessModel(status: R.status(
            listening: [], bind: ["192.168.1.20"], failures: ["192.168.1.20": "Address already in use"]
        ))
        #expect(bindFailed.header == RemoteAccessModel.Header(
            level: .problem, text: "Not reachable: 192.168.1.20: Address already in use", detail: RemoteAccessModel.checkAddressText
        ))
        let waiting = RemoteAccessModel(status: R.status(listening: [], bind: ["192.168.1.20"]))
        #expect(waiting.header == RemoteAccessModel.Header(
            level: .problem, text: RemoteAccessModel.notListeningText, detail: RemoteAccessModel.checkAddressText
        ))
    }

    @Test func theNetworkSectionShowsOnlyWhileOn() {
        #expect(!RemoteAccessModel(status: R.status(enabled: false, listening: [])).showsNetwork)
        #expect(!RemoteAccessModel(status: nil).showsNetwork)
        #expect(RemoteAccessModel(status: R.status(bind: ["192.168.1.20"])).showsNetwork)
    }

    // MARK: New devices (#964)

    @Test func theNewDevicePolicyMapsToInvitationOnly() {
        #expect(RemoteAccessModel.NewDevicePolicy(invitationOnly: true) == .invitationOnly)
        #expect(RemoteAccessModel.NewDevicePolicy(invitationOnly: false) == .invitationOrApproval)
        #expect(RemoteAccessModel.NewDevicePolicy.invitationOnly.invitationOnly)
        #expect(!RemoteAccessModel.NewDevicePolicy.invitationOrApproval.invitationOnly)
        #expect(RemoteAccessModel.NewDevicePolicy.invitationOnly.title == "With an invitation only")
        #expect(RemoteAccessModel.NewDevicePolicy.invitationOrApproval.title == "With an invitation or my approval")
    }

    // MARK: Full Disk Access pointer (#964)

    @Test func theFullDiskAccessPointerShowsOnlyForThisMacWhileOnAndMissing() {
        let notice = FullDiskAccessNotice.make(fullDiskAccess: false, isConnected: true, hostName: "this Mac", appName: "Percolator")
        #expect(RemoteAccessModel.showsFullDiskAccessPointer(isThisMac: true, isEnabled: true, notice: notice))
        #expect(!RemoteAccessModel.showsFullDiskAccessPointer(isThisMac: true, isEnabled: false, notice: notice))
        #expect(!RemoteAccessModel.showsFullDiskAccessPointer(isThisMac: false, isEnabled: true, notice: notice))
        #expect(!RemoteAccessModel.showsFullDiskAccessPointer(isThisMac: true, isEnabled: true, notice: nil))
    }

    @Test func theAddressOptionsSkipLoopbackAndEndWithAllInterfaces() {
        let model = RemoteAccessModel(status: R.status(), interfaces: [R.lo, R.wifi, R.lo6, R.tailscale, R.wifi])
        #expect(model.addressOptions.map(\.id) == ["192.168.1.20", "100.64.0.2", "0.0.0.0"])
        #expect(model.addressOptions.first?.title == "Wi-Fi · 192.168.1.20")
        #expect(model.addressOptions.last?.allInterfaces == true)
    }

    @Test func anEmptyInterfaceListStillOffersAllInterfaces() {
        let model = RemoteAccessModel(status: R.status(bind: ["0.0.0.0"]), interfaces: [])
        #expect(model.addressOptions.map(\.id) == ["0.0.0.0"])
        #expect(model.selectedAddressID == "0.0.0.0")
        #expect(model.warning == RemoteAccessModel.allInterfacesWarning)
    }

    @Test func theSelectionFollowsTheConfiguredBind() {
        let wifi = RemoteAccessModel(status: R.status(bind: ["192.168.1.20"]), interfaces: [R.wifi, R.tailscale])
        #expect(wifi.selectedAddressID == "192.168.1.20")
        #expect(wifi.warning == nil)
        #expect(RemoteAccessModel(status: R.status(), interfaces: [R.wifi]).selectedAddressID == nil)
    }

    @Test func aBindThatIsNoInterfaceGetsItsOwnOptionSoTheSelectionIsValid() {
        let model = RemoteAccessModel(status: R.status(bind: ["10.9.9.9", "10.9.9.10"]), interfaces: [R.wifi])
        #expect(model.addressOptions.first?.title == "10.9.9.9, 10.9.9.10")
        #expect(model.selectedAddressID == model.addressOptions.first?.id)
        #expect(model.warning == nil)
        let wildcard = RemoteAccessModel(status: R.status(bind: ["::"]), interfaces: [])
        #expect(wildcard.warning != nil)
        #expect(wildcard.addressOptions.first?.allInterfaces == true)
    }

    @Test func theDefaultAddressPrefersPrivateIPv4OnARealInterface() {
        let bridge = RemoteInterface(name: "bridge100", address: "192.168.64.1", label: "Bridge", kind: .other)
        let vmnet = RemoteInterface(name: "vmenet0", address: "10.0.0.1", label: "VM", kind: .other)
        let global6 = RemoteInterface(name: "en0", address: "2001:db8::5", label: "Wi-Fi", kind: .wifi)
        let ula6 = RemoteInterface(name: "en0", address: "fd00::5", label: "Wi-Fi", kind: .wifi)
        let linkLocal6 = RemoteInterface(name: "en0", address: "fe80::1", label: "Wi-Fi", kind: .wifi)
        let publicV4 = RemoteInterface(name: "en1", address: "203.0.113.9", label: "Ethernet", kind: .ethernet)
        let otherV4 = RemoteInterface(name: "pdp_ip0", address: "172.20.1.1", label: "Cellular", kind: .other)
        let all = [bridge, global6, linkLocal6, vmnet, ula6, otherV4, publicV4, R.tailscale, R.wifi]
        let model = RemoteAccessModel(status: R.status(), interfaces: all)
        #expect(model.addressOptions.map(\.id) == [
            "100.64.0.2", "192.168.1.20", "172.20.1.1", "203.0.113.9", "fd00::5", "2001:db8::5", "fe80::1",
            "192.168.64.1", "10.0.0.1", "0.0.0.0",
        ])
        #expect(model.bestAddress == "100.64.0.2")
        // Without a better one: IPv4 before IPv6, never the bridge or a global IPv6 first.
        let poor = RemoteAccessModel(status: R.status(), interfaces: [bridge, global6, otherV4])
        #expect(poor.bestAddress == "172.20.1.1")
        let only6 = RemoteAccessModel(status: R.status(), interfaces: [bridge, global6])
        #expect(only6.bestAddress == "2001:db8::5")
    }

    @Test func theSectionShowsTheStatusHostKeyWithNoInvitationOpen() {
        #expect(RemoteAccessModel.plainEncryptionText == "Encrypted end to end")
        let model = RemoteAccessModel(status: R.status(hostKey: R.key.base64URL))
        #expect(model.encryptionText == "Encrypted end to end · key 0108…d3da")
        // Kept once remote access is off (the key is never replaced).
        #expect(RemoteAccessModel(status: R.status(enabled: false, listening: [], hostKey: R.key.base64URL)).hostKey == R.key.base64URL)
        // No key yet, or an older daemon: plain.
        #expect(RemoteAccessModel(status: R.status(hostKey: nil)).encryptionText == RemoteAccessModel.plainEncryptionText)
        #expect(RemoteAccessModel(status: R.status(hostKey: "!!")).encryptionText == RemoteAccessModel.plainEncryptionText)
    }

    @Test func thePairSheetUsesTheStatusKeyAndFallsBackToTheInvitations() {
        let other = Data((0..<32).map { UInt8(255 - $0) }).base64URL
        let invitation = Invitation(id: "i", link: "l", urls: [], hostKey: other, expiresAt: .distantFuture)
        #expect(RemoteAccessModel.pairSheetEncryptionText(status: R.status(hostKey: R.key.base64URL), invitation: invitation)
            == "Encrypted end to end · key 0108…d3da")
        #expect(RemoteAccessModel.pairSheetEncryptionText(status: R.status(), invitation: invitation)
            == "Encrypted end to end · key fffe…e1e0")
        #expect(RemoteAccessModel.pairSheetEncryptionText(status: nil, invitation: invitation) == "Encrypted end to end · key fffe…e1e0")
        #expect(RemoteAccessModel.pairSheetEncryptionText(status: R.status(), invitation: nil) == RemoteAccessModel.plainEncryptionText)
    }

    @Test func noAddressIsNotSaidWhileTheInterfacesAreStillLoading() {
        let loading = RemoteAccessModel(status: R.status(), interfaces: [], interfacesLoaded: false)
        #expect(loading.networkAddressHint == nil)
        #expect(RemoteAccessModel(status: R.status(), interfaces: [], interfacesLoaded: true).networkAddressHint == RemoteAccessModel.noAddressHint)
        #expect(RemoteAccessModel(status: R.status(), interfaces: [], interfacesFailed: true, interfacesLoaded: false).networkAddressHint
            == RemoteAccessModel.interfacesFailedHint)
    }

    // MARK: Writes

    /// #964: there is no "This Mac only": turning on listens on the best real address at once.
    @Test(arguments: [[String](), ["127.0.0.1"], ["::1"]])
    func enablingWithoutANetworkBindBindsTheBestAddress(bind: [String]) {
        let model = RemoteAccessModel(status: R.status(enabled: false, listening: [], bind: bind), interfaces: [R.lo, R.wifi, R.tailscale])
        #expect(model.enableParams(true) == RemoteConfigureParams(enabled: true, bind: ["192.168.1.20"]))
        #expect(RemoteAccessModel(status: nil, interfaces: [R.wifi]).enableParams(true)
            == RemoteConfigureParams(enabled: true, bind: ["192.168.1.20"]))
    }

    /// No real address (or the list not read yet): nothing is written, the section asks for an address instead; All
    /// interfaces is never picked for the person.
    @Test(arguments: [[RemoteInterface](), [R.lo], [R.lo, R.lo6]])
    func enablingWithoutARealAddressWritesNothing(interfaces: [RemoteInterface]) {
        let model = RemoteAccessModel(status: R.status(enabled: false, listening: [], bind: []), interfaces: interfaces)
        #expect(model.enableParams(true) == nil)
        #expect(model.bestAddress == nil)
    }

    @Test func enablingAndDisablingKeepTheConfiguredNetworkBind() {
        let model = RemoteAccessModel(status: R.status(enabled: false, bind: ["192.168.1.20"]))
        #expect(model.enableParams(true) == RemoteConfigureParams(enabled: true))
        #expect(model.enableParams(false) == RemoteConfigureParams(enabled: false))
        // Off never needs an address, even on a loopback bind.
        #expect(RemoteAccessModel(status: R.status(bind: ["127.0.0.1"]), interfaces: []).enableParams(false)
            == RemoteConfigureParams(enabled: false))
    }

    @Test(arguments: [[RemoteInterface](), [R.lo], [R.lo, R.lo6]])
    func noRealAddressSaysWhyAndStillOffersAllInterfaces(interfaces: [RemoteInterface]) {
        let model = RemoteAccessModel(status: R.status(), interfaces: interfaces)
        #expect(!model.hasNetworkAddress)
        #expect(model.networkAddressHint == RemoteAccessModel.noAddressHint)
        // All interfaces stays available, as an explicit choice that says so.
        #expect(model.addressParams(id: "0.0.0.0") == RemoteConfigureParams(bind: ["0.0.0.0"], allInterfaces: true))
    }

    @Test func aFailedInterfaceListSaysSoInTheHint() {
        let model = RemoteAccessModel(status: R.status(), interfaces: [], interfacesFailed: true)
        #expect(model.networkAddressHint == RemoteAccessModel.interfacesFailedHint)
        #expect(model.bestAddress == nil)
        let kept = RemoteAccessModel(status: R.status(), interfaces: [R.wifi], interfacesFailed: true)
        #expect(kept.networkAddressHint == nil)
        #expect(kept.bestAddress == "192.168.1.20")
    }

    @Test func pickingAnAddressWritesItAndAWildcardSaysSo() {
        let model = RemoteAccessModel(status: R.status(bind: ["192.168.1.20"]), interfaces: [R.wifi, R.tailscale])
        #expect(model.addressParams(id: "100.64.0.2") == RemoteConfigureParams(bind: ["100.64.0.2"]))
        #expect(model.addressParams(id: "0.0.0.0") == RemoteConfigureParams(bind: ["0.0.0.0"], allInterfaces: true))
        #expect(model.addressParams(id: "1.2.3.4") == nil)
    }

    /// Turning on with no real address waits for a pick: that pick turns it on too.
    @Test func pickingAnAddressWhileTurningOnEnablesWithIt() {
        let model = RemoteAccessModel(status: R.status(enabled: false, listening: [], bind: []), interfaces: [])
        #expect(model.addressParams(id: "0.0.0.0", enabling: true)
            == RemoteConfigureParams(enabled: true, bind: ["0.0.0.0"], allInterfaces: true))
    }

    @Test func invitationOnlyWritesThrough() {
        let model = RemoteAccessModel(status: R.status())
        #expect(model.invitationOnlyParams(true) == RemoteConfigureParams(invitationOnly: true))
        #expect(!model.invitationOnly)
    }

    // MARK: Port

    @Test(arguments: [("7420", UInt16(7420)), (" 1 ", 1), ("65535", 65535)])
    func validPorts(text: String, port: UInt16) {
        #expect(RemoteAccessModel.port(from: text) == .success(port))
    }

    @Test(arguments: ["", " ", "abc", "-1", "7a", "1.5", "٣٣"])
    func notANumberIsRefused(text: String) {
        #expect(RemoteAccessModel.port(from: text) == .failure(.notANumber))
    }

    @Test(arguments: ["0", "00", "65536", "99999999999"])
    func outOfRangeIsRefused(text: String) {
        #expect(RemoteAccessModel.port(from: text) == .failure(.outOfRange))
    }

    // MARK: Pairing

    @Test func pairingExplainsWhyItIsUnavailable() {
        #expect(RemoteAccessModel(status: nil).pairing == .unavailable(RemoteAccessModel.unknownHint))
        #expect(RemoteAccessModel(status: R.status(enabled: false, listening: [])).pairHint == RemoteAccessModel.offHint)
        #expect(RemoteAccessModel(status: R.status(listening: [])).pairHint == RemoteAccessModel.notListeningHint)
        #expect(RemoteAccessModel(status: R.status(listening: [], failures: ["127.0.0.1": "in use"])).canPair == false)
    }

    @Test func pairingIsAvailableWhileListeningOnTheNetwork() {
        let model = RemoteAccessModel(status: R.status(listening: ["192.168.1.20:7420"], bind: ["192.168.1.20"]))
        #expect(model.canPair)
        #expect(model.pairHint == RemoteAccessModel.availableHint)
    }

    /// #964: a loopback-only listener can't be reached by the device the invitation is for.
    @Test func pairingWaitsForANetworkAddress() {
        let model = RemoteAccessModel(status: R.status(bind: ["127.0.0.1"]))
        #expect(!model.canPair)
        #expect(model.pairHint == RemoteAccessModel.chooseAddressText)
    }

    /// M2: a second lockout edit (a toggle after a typed port's blur) queues behind the first instead of dropping it.
    @Test func aSecondPendingEditQueuesBehindTheFirst() throws {
        var pending = RemoteAccessModel.PendingEdits<String>()
        pending.ask(.port, "port 9000")
        pending.ask(.invitationOnly, "invitation only")
        let first = try #require(pending.current)
        #expect(first.change == .port)
        #expect(first.action == "port 9000")
        #expect(pending.resolve(first.id) == first)
        #expect(pending.current?.change == .invitationOnly)
        // The dialog's dismissal after the button resolves the shown id again: the next edit stays.
        #expect(pending.resolve(first.id) == nil)
        #expect(pending.current?.action == "invitation only")
    }

    /// A newer edit of the same kind replaces the queued one in place (the older never applied).
    @Test func aNewerEditOfTheSameKindReplacesTheQueuedOne() {
        var pending = RemoteAccessModel.PendingEdits<String>()
        pending.ask(.port, "port 9000")
        pending.ask(.invitationOnly, "invitation only")
        pending.ask(.port, "port 9001")
        #expect(pending.edits.map(\.action) == ["port 9001", "invitation only"])
    }
}

// MARK: - Invitation sheet

@Suite(.timeLimit(.minutes(1))) struct InvitationSheetModelTests {
    static let t0 = Date(timeIntervalSince1970: 1_000_000)
    static let device = Device(id: "d-1", name: "iPhone", publicKey: "k", addedAt: t0)

    static func invitation(expiring seconds: TimeInterval = 300, urls: [String] = ["ws://192.168.1.20:7420", "ws://100.64.0.2:7420/"]) -> Invitation {
        Invitation(id: "i-1", link: "percolator://pair?x=1", urls: urls, hostKey: "k", expiresAt: t0.addingTimeInterval(seconds))
    }

    @Test func noInvitationAndNoResultIsNone() {
        let model = InvitationSheetModel(invitation: nil, result: nil, now: Self.t0)
        #expect(model.state == .none)
        #expect(model.countdown == nil && model.triesText == nil && model.link == nil)
        #expect(!model.showsCode)
    }

    @Test func anOpenInvitationWaitsAndCountsDown() {
        let model = InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0)
        #expect(model.state == .waiting)
        #expect(model.countdown == "5:00")
        #expect(model.showsCode)
        #expect(model.link == "percolator://pair?x=1")
        #expect(InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0.addingTimeInterval(268)).countdown == "0:32")
        #expect(InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0.addingTimeInterval(240.4)).countdown == "1:00")
    }

    @Test func theCountdownClampsAtZero() {
        let model = InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0.addingTimeInterval(9_999))
        #expect(model.countdown == "0:00")
        #expect(model.state == .expired)
        #expect(!model.showsCode)
    }

    @Test func anInvitationExpiredWhenTheSheetOpensIsExpired() {
        let model = InvitationSheetModel(invitation: Self.invitation(expiring: -5), result: nil, now: Self.t0)
        #expect(model.state == .expired)
        #expect(model.countdown == "0:00")
        #expect(model.resultTitle == "This code expired.")
    }

    @Test func theExactExpiryInstantIsExpired() {
        #expect(InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0.addingTimeInterval(300)).state == .expired)
        #expect(InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0.addingTimeInterval(299.9)).state == .waiting)
    }

    @Test func theHostsResultWinsOverTheLocalClock() {
        let paired = InvitationResult(id: "i-1", outcome: .paired, device: Self.device)
        // The local clock says expired, the host says it paired: paired.
        let model = InvitationSheetModel(invitation: Self.invitation(), result: paired, now: Self.t0.addingTimeInterval(400))
        #expect(model.state == .paired(deviceName: "iPhone"))
        #expect(model.resultTitle == "iPhone is paired.")
        #expect(model.resultDetail == "Not you? Revoke it in Devices.")
    }

    @Test func resultsWithoutAnInvitationShowTheirOutcome() {
        func state(_ outcome: InvitationOutcome, device: Device? = nil) -> InvitationSheetModel.State {
            InvitationSheetModel(invitation: nil, result: InvitationResult(id: "i-1", outcome: outcome, device: device), now: Self.t0).state
        }
        #expect(state(.paired, device: Self.device) == .paired(deviceName: "iPhone"))
        #expect(state(.paired) == .paired(deviceName: nil))
        #expect(state(.expired) == .expired)
        #expect(state(.cancelled) == .cancelled)
        let nameless = InvitationSheetModel(invitation: nil, result: InvitationResult(id: "i", outcome: .paired), now: Self.t0)
        #expect(nameless.resultTitle == "The device is paired.")
        let cancelled = InvitationSheetModel(invitation: nil, result: InvitationResult(id: "i", outcome: .cancelled), now: Self.t0)
        #expect(cancelled.resultTitle == "This code was cancelled.")
        #expect(cancelled.resultDetail == "Make a new code to pair a device.")
    }

    @Test func theSheetShowsTheSpinnerOnlyWhileCreating() {
        let none = InvitationSheetModel(invitation: nil, result: nil, now: Self.t0)
        #expect(none.phase(isCreating: true, createError: nil) == .creating)
        #expect(none.phase(isCreating: false, createError: nil) == .empty)
        #expect(none.phase(isCreating: false, createError: "boom") == .error("boom"))
        #expect(none.phase(isCreating: true, createError: "boom") == .error("boom"))
    }

    @Test func theSheetPhaseFollowsTheInvitation() {
        let open = InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0)
        #expect(open.phase(isCreating: false, createError: nil) == .code)
        #expect(open.phase(isCreating: true, createError: nil) == .code)
        let expired = InvitationSheetModel(invitation: Self.invitation(expiring: -1), result: nil, now: Self.t0)
        #expect(expired.phase(isCreating: false, createError: nil) == .result)
    }

    @Test func aRefusedNewCodeKeepsTheOpenCodeVisible() {
        let open = InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0)
        #expect(open.phase(isCreating: false, createError: "refused") == .code)
        #expect(open.showsCode)
    }

    @Test func aCreateInProgressShowsTheSpinnerNotTheOldCodesEnd() {
        let cancelled = InvitationSheetModel(invitation: nil, result: InvitationResult(id: "i", outcome: .cancelled), now: Self.t0)
        #expect(cancelled.phase(isCreating: false, createError: nil) == .result)
        #expect(cancelled.phase(isCreating: true, createError: nil) == .creating)
        let expired = InvitationSheetModel(invitation: Self.invitation(expiring: -1), result: nil, now: Self.t0)
        #expect(expired.phase(isCreating: true, createError: nil) == .creating)
        let paired = InvitationSheetModel(invitation: nil, result: InvitationResult(id: "i", outcome: .paired, device: nil), now: Self.t0)
        #expect(paired.phase(isCreating: true, createError: nil) == .result)
    }

    @Test func triesListsTheRoutesWithoutSchemes() {
        let model = InvitationSheetModel(invitation: Self.invitation(), result: nil, now: Self.t0)
        #expect(model.triesText == "Tries: 192.168.1.20:7420 → 100.64.0.2:7420")
        let one = InvitationSheetModel(invitation: Self.invitation(urls: ["wss://mac.example.com"]), result: nil, now: Self.t0)
        #expect(one.triesText == "Tries: mac.example.com")
        #expect(InvitationSheetModel(invitation: Self.invitation(urls: []), result: nil, now: Self.t0).triesText == nil)
        #expect(InvitationSheetModel.stripScheme("192.168.1.20:7420") == "192.168.1.20:7420")
    }
}

// MARK: - Applying changes (against This Mac's store)

private final class ConfigLink: DaemonLink, Sendable {
    let welcome = Welcome(
        protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: "mac"),
        snapshot: Snapshot(projects: [], sessions: []), seq: 0
    )
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private struct State {
        var status = R.status(enabled: false, listening: [], bind: [])
        var refusal: ProtocolError?
        var interfacesFail = false
        var statusFails = false
        var requests: [Request] = []
        var createRefusal: ProtocolError?
        /// The daemon opens the invitation but the answer doesn't reach the client.
        var dropCreateAnswer = false
        var created = 0
    }
    private let state = Mutex(State())
    private let gate = Mutex<(AsyncStream<Void>, AsyncStream<Void>.Continuation)?>(nil)

    init() { (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self) }

    var requests: [Request] { state.withLock { $0.requests } }
    func refuse(with error: ProtocolError?) { state.withLock { $0.refusal = error } }
    func failInterfaces() { state.withLock { $0.interfacesFail = true } }
    func failStatus(_ fail: Bool) { state.withLock { $0.statusFails = fail } }
    func refuseCreate(with error: ProtocolError?) { state.withLock { $0.createRefusal = error } }
    func dropCreateAnswers(_ drop: Bool) { state.withLock { $0.dropCreateAnswer = drop } }
    /// The invitation the daemon has open.
    var openInvitation: Invitation? { state.withLock { $0.status.invitation } }

    /// Holds the answers to `remote.configure` and `invitation.create` until `release()`.
    func hold() { gate.withLock { $0 = AsyncStream.makeStream(of: Void.self) } }
    func release() { gate.withLock { let held = $0; $0 = nil; return held }?.1.finish() }

    private func waitIfHeld() async {
        if let held = gate.withLock({ $0?.0 }) { for await _ in held {} }
    }

    func request(_ request: Request) async throws -> Response {
        state.withLock { $0.requests.append(request) }
        switch request {
        case .invitationCreate:
            await waitIfHeld()
            return state.withLock { state in
                if let refusal = state.createRefusal { return .failure(refusal) }
                state.created += 1
                let invitation = Invitation(
                    id: "inv-\(state.created)", link: "percolator://pair?n=\(state.created)", urls: ["ws://127.0.0.1:7420"],
                    hostKey: "k", expiresAt: .now.addingTimeInterval(300)
                )
                state.status.invitation = invitation
                if state.dropCreateAnswer { return .failure(ProtocolError(code: .internalError, message: "lost")) }
                return .invitation(invitation)
            }
        case .invitationCancel(let id):
            return state.withLock { state in
                guard state.status.invitation?.id == id else { return .failure(ProtocolError(code: .notFound, message: "gone")) }
                state.status.invitation = nil
                return .accepted
            }
        case .deviceList: return .devices([])
        case .remoteStatus:
            return state.withLock { state in
                state.statusFails ? .failure(ProtocolError(code: .internalError, message: "x")) : .remoteStatus(state.status)
            }
        case .remoteInterfaces:
            if state.withLock({ $0.interfacesFail }) { return .failure(ProtocolError(code: .internalError, message: "x")) }
            return .remoteInterfaces([R.wifi])
        case .remoteConfigure(let params):
            await waitIfHeld()
            return state.withLock { state in
                if let refusal = state.refusal { return .failure(refusal) }
                if let enabled = params.enabled { state.status.enabled = enabled }
                if let bind = params.bind { state.status.bind = bind }
                if let port = params.port { state.status.port = port }
                state.status.listening = state.status.enabled ? ["127.0.0.1:7420"] : []
                return .remoteStatus(state.status)
            }
        default: return .accepted
        }
    }

    func close() async { continuation.finish() }
}

private struct ConfigConnector: DaemonConnecting {
    let link: ConfigLink
    func connect() async throws -> any DaemonLink { link }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct RemoteAccessFlowTests {
    private func connected(_ link: ConfigLink) async throws -> DaemonStore {
        let store = DaemonStore(connector: ConfigConnector(link: link))
        store.start()
        let loaded = await HostScopeFixtures.eventually { store.remoteStatus != nil }
        try #require(loaded)
        return store
    }

    @Test func enablingAppliesAndTheStatusFollows() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        let params = try #require(RemoteAccessModel(status: store.remoteStatus, interfaces: [R.wifi]).enableParams(true))
        await flow.apply(params, store: store)
        #expect(flow.errorMessage == nil && !flow.inFlight)
        #expect(link.requests.contains(.remoteConfigure(RemoteConfigureParams(enabled: true, bind: ["192.168.1.20"]))))
        let model = RemoteAccessModel(status: store.remoteStatus)
        #expect(model.isEnabled && model.canPair)
        await store.stop()
    }

    @Test func aRefusedConfigureIsShownAndLeavesTheStatus() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let before = store.remoteStatus
        link.refuse(with: ProtocolError(code: .invalidRequest, message: "port 0 is not valid"))
        let flow = RemoteAccessFlow()
        await flow.apply(RemoteConfigureParams(port: 0), store: store)
        #expect(flow.errorMessage?.isEmpty == false)
        #expect(store.remoteStatus == before)
        #expect(!flow.inFlight)
        flow.dismissError()
        #expect(flow.errorMessage == nil)
        await store.stop()
    }

    @Test func aConfigureWithNoLinkIsShownNotThrown() async {
        let store = DaemonStore(connector: ConfigConnector(link: ConfigLink()))
        let flow = RemoteAccessFlow()
        await flow.apply(RemoteConfigureParams(enabled: true), store: store)
        #expect(flow.errorMessage != nil)
        #expect(!flow.inFlight)
    }

    @Test func interfacesLoadAndAFailureKeepsTheLastList() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        #expect(flow.interfaces.isEmpty)
        await flow.loadInterfaces(store: store)
        #expect(flow.interfaces == [R.wifi])
        #expect(!flow.interfacesFailed)
        link.failInterfaces()
        await flow.loadInterfaces(store: store)
        #expect(flow.interfaces == [R.wifi])
        #expect(flow.interfacesFailed)
        await store.stop()
    }

    @Test func aFailedFirstInterfaceLoadLeavesAnEmptyListAndTheFlag() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        link.failInterfaces()
        let flow = RemoteAccessFlow()
        await flow.loadInterfaces(store: store)
        #expect(flow.interfaces.isEmpty && flow.interfacesFailed)
        let model = RemoteAccessModel(status: store.remoteStatus, interfaces: flow.interfaces, interfacesFailed: flow.interfacesFailed)
        #expect(model.enableParams(true) == nil)
        await store.stop()
    }

    private func configures(_ link: ConfigLink) -> [RemoteConfigureParams] {
        link.requests.compactMap { if case .remoteConfigure(let params) = $0 { params } else { nil } }
    }

    @Test func aSecondApplyWhileOneIsInFlightIsDropped() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        link.hold()
        let first = Task { await flow.apply(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"]), store: store) }
        let sent = await HostScopeFixtures.eventually { flow.inFlight && !configures(link).isEmpty }
        try #require(sent)
        await flow.apply(RemoteConfigureParams(port: 9000), store: store)
        #expect(configures(link).count == 1)
        link.release()
        await first.value
        #expect(!flow.inFlight && flow.errorMessage == nil)
        #expect(configures(link) == [RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"])])
        await store.stop()
    }

    private func statusReads(_ link: ConfigLink) -> Int { link.requests.filter { $0 == .remoteStatus }.count }

    private func interfaceReads(_ link: ConfigLink) -> Int { link.requests.filter { $0 == .remoteInterfaces }.count }

    @Test func monitorReadsAnUnknownStatusOnceThenStopsReadingIt() async throws {
        let link = ConfigLink()
        link.failStatus(true)
        let store = DaemonStore(connector: ConfigConnector(link: link))
        store.start()
        let failed = await HostScopeFixtures.eventually {
            store.connection == .connected(daemonVersion: "test") && statusReads(link) >= 1
        }
        try #require(failed)
        #expect(store.remoteStatus == nil, "the connect-time read failed")
        link.failStatus(false)
        let flow = RemoteAccessFlow(refreshInterval: .milliseconds(10))
        let statusBefore = statusReads(link)
        let interfacesBefore = interfaceReads(link)
        let monitor = Task { await flow.monitor(store: store) }
        let ticked = await HostScopeFixtures.eventually { interfaceReads(link) >= interfacesBefore + 3 }
        #expect(ticked)
        #expect(store.remoteStatus != nil, "a tick recovers the status")
        #expect(statusReads(link) == statusBefore + 1, "read once while unknown, then left to the daemon's pushes")
        monitor.cancel()
        await monitor.value
        await store.stop()
    }

    @Test func monitorRereadsTheInterfacesButNotAKnownStatus() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow(refreshInterval: .milliseconds(10))
        let statusBefore = statusReads(link)
        let interfacesBefore = interfaceReads(link)
        let monitor = Task { await flow.monitor(store: store) }
        let ticked = await HostScopeFixtures.eventually { interfaceReads(link) >= interfacesBefore + 2 }
        #expect(ticked)
        #expect(flow.interfacesLoaded && flow.interfaces == [R.wifi])
        #expect(statusReads(link) == statusBefore, "the status is pushed by the daemon, never polled")
        monitor.cancel()
        await monitor.value
        let after = interfaceReads(link)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(interfaceReads(link) <= after + 1)
        await store.stop()
    }

    @Test func monitorSkipsTicksWhileAConfigureIsInFlight() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow(refreshInterval: .milliseconds(10))
        link.hold()
        let first = Task { await flow.apply(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"]), store: store) }
        let sent = await HostScopeFixtures.eventually { flow.inFlight && !configures(link).isEmpty }
        try #require(sent)
        let before = interfaceReads(link)
        let monitor = Task { await flow.monitor(store: store) }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(interfaceReads(link) == before && !flow.interfacesLoaded)
        link.release()
        await first.value
        let resumed = await HostScopeFixtures.eventually { interfaceReads(link) > before }
        #expect(resumed)
        monitor.cancel()
        await monitor.value
        await store.stop()
    }

    @Test func aStatusReadStartedBeforeANewInvitationDoesNotEraseIt() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let pairing = PairingFlow()
        let refresh = Task { try? await store.refreshRemote() }
        await pairing.start(store: store)?.value
        await refresh.value
        #expect(store.invitation?.id == "inv-1")
        await store.stop()
    }

    @Test func aPortTypedDuringAChangeIsAppliedAfterIt() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        link.hold()
        let first = Task { await flow.apply(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"]), store: store) }
        let sent = await HostScopeFixtures.eventually { flow.inFlight && !configures(link).isEmpty }
        try #require(sent)
        await flow.commitPort(9000, store: store)
        await flow.commitPort(9001, store: store)
        #expect(flow.queuedPort == 9001, "the latest typed port wins")
        #expect(configures(link).count == 1)
        link.release()
        await first.value
        #expect(flow.queuedPort == nil && !flow.inFlight)
        #expect(configures(link).last == RemoteConfigureParams(port: 9001))
        #expect(store.remoteStatus?.port == 9001)
        await store.stop()
    }

    @Test func aQueuedPortEqualToTheCurrentOneIsNotWritten() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        link.hold()
        let first = Task { await flow.apply(RemoteConfigureParams(enabled: true, bind: ["127.0.0.1"]), store: store) }
        let sent = await HostScopeFixtures.eventually { flow.inFlight && !configures(link).isEmpty }
        try #require(sent)
        await flow.commitPort(7420, store: store)
        link.release()
        await first.value
        #expect(configures(link).count == 1)
        await store.stop()
    }

    @Test func aPortWithNothingInFlightIsWrittenAtOnce() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = RemoteAccessFlow()
        await flow.commitPort(9000, store: store)
        #expect(configures(link) == [RemoteConfigureParams(port: 9000)])
        #expect(flow.queuedPort == nil)
        await store.stop()
    }
}

// MARK: - Pair sheet flow

@MainActor @Suite(.timeLimit(.minutes(1))) struct PairingFlowTests {
    private func connected(_ link: ConfigLink) async throws -> DaemonStore {
        let store = DaemonStore(connector: ConfigConnector(link: link))
        store.start()
        let loaded = await HostScopeFixtures.eventually { store.remoteStatus != nil }
        try #require(loaded)
        return store
    }

    private func count(_ link: ConfigLink, _ wanted: Request) -> Int {
        link.requests.filter { $0 == wanted }.count
    }

    private func creates(_ link: ConfigLink) -> Int { count(link, .invitationCreate) }

    @Test func startMakesOneInvitationAndNewCodeReplacesIt() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        let first = flow.start(store: store)
        #expect(flow.isCreating)
        flow.start(store: store)
        await first?.value
        #expect(creates(link) == 1, "a second appearance doesn't make another code")
        #expect(store.invitation?.id == "inv-1" && !flow.isCreating && flow.createError == nil)
        await flow.create(store: store)?.value
        #expect(store.invitation?.id == "inv-2")
        await store.stop()
    }

    @Test func newCodeWhileOneIsBeingMadeDoesNothing() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        link.hold()
        let first = flow.start(store: store)
        #expect(flow.create(store: store) == nil)
        link.release()
        await first?.value
        #expect(creates(link) == 1)
        await store.stop()
    }

    @Test func closingCancelsTheOpenInvitation() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        await flow.start(store: store)?.value
        await flow.close(store: store).value
        #expect(count(link, .invitationCancel(id: "inv-1")) == 1)
        #expect(store.invitation == nil && link.openInvitation == nil && flow.isClosed)
        await store.stop()
    }

    @Test func closingTwiceCancelsOnce() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        await flow.start(store: store)?.value
        let first = flow.close(store: store)
        let second = flow.close(store: store)
        await first.value
        await second.value
        #expect(count(link, .invitationCancel(id: "inv-1")) == 1)
        await store.stop()
    }

    @Test func closingBeforeTheAnswerArrivesCancelsTheLateInvitation() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        link.hold()
        flow.start(store: store)
        let sent = await HostScopeFixtures.eventually { creates(link) == 1 }
        try #require(sent)
        let closing = flow.close(store: store)
        link.release()
        await closing.value
        #expect(count(link, .invitationCancel(id: "inv-1")) == 1)
        #expect(store.invitation == nil && link.openInvitation == nil)
        #expect(!flow.isCreating)
        await store.stop()
    }

    @Test func newCodeRacingACloseLeavesNothingOpen() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        await flow.start(store: store)?.value
        link.hold()
        let replacing = flow.create(store: store)
        let sent = await HostScopeFixtures.eventually { creates(link) == 2 }
        try #require(sent)
        let closing = flow.close(store: store)
        #expect(flow.create(store: store) == nil, "no new code once closed")
        link.release()
        await replacing?.value
        await closing.value
        #expect(creates(link) == 2)
        #expect(store.invitation == nil && link.openInvitation == nil)
        await store.stop()
    }

    @Test func aRefusedCreateShowsTheErrorAndNewCodeRetries() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        link.refuseCreate(with: ProtocolError(code: .remoteUnavailable, message: "no listener"))
        await flow.start(store: store)?.value
        #expect(flow.createError?.isEmpty == false && !flow.isCreating && store.invitation == nil)
        let model = InvitationSheetModel(invitation: nil, result: nil, now: .now)
        #expect(model.phase(isCreating: flow.isCreating, createError: flow.createError) != .empty)
        link.refuseCreate(with: nil)
        await flow.create(store: store)?.value
        #expect(flow.createError == nil && store.invitation?.id == "inv-1")
        await store.stop()
    }

    @Test func closingAfterARefusedCreateCancelsNothing() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        link.refuseCreate(with: ProtocolError(code: .remoteUnavailable, message: "no listener"))
        await flow.start(store: store)?.value
        await flow.close(store: store).value
        #expect(!link.requests.contains { if case .invitationCancel = $0 { true } else { false } })
        await store.stop()
    }

    @Test func aLostAnswerIsFoundInTheStatusAndCancelledOnClose() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        link.dropCreateAnswers(true)
        await flow.start(store: store)?.value
        #expect(flow.createError != nil && store.invitation == nil)
        #expect(link.openInvitation != nil, "the daemon opened it anyway")
        await flow.close(store: store).value
        #expect(link.openInvitation == nil && store.invitation == nil)
        #expect(count(link, .invitationCancel(id: "inv-1")) == 1)
        await store.stop()
    }

    @Test func closeForgetsHowTheLastInvitationEnded() async throws {
        let link = ConfigLink()
        let store = try await connected(link)
        let flow = PairingFlow()
        await flow.start(store: store)?.value
        await flow.close(store: store).value
        #expect(store.invitationResult == nil)
        await store.stop()
    }
}
