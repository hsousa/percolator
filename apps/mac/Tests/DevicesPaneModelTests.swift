import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Synchronization
import Testing
@testable import Percolator_Dev

/// A daemon that knows `devices`, answers `remote.status` with `status`, `device.revoke` per `revokeAnswer` (removing
/// the device and publishing `devices` on success, like the daemon), and sends whatever events the test yields.
final class DevicesLink: DaemonLink, Sendable {
    let welcome: Welcome
    let events: AsyncStream<SequencedEvent>
    private let continuation: AsyncStream<SequencedEvent>.Continuation
    private struct State {
        var seq: UInt64 = 0
        var devices: [Device]
        var status: RemoteStatus
        var revokeAnswer: Response?
        var requests: [Request] = []
    }
    private let state: Mutex<State>

    init(host: String = "mac", devices: [Device], status: RemoteStatus = RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], connections: 0)) {
        welcome = Welcome(
            protocolVersion: ProtocolVersion.current, daemonVersion: "test", hostID: HostID(rawValue: host),
            snapshot: Snapshot(projects: [], sessions: []), seq: 0
        )
        (events, continuation) = AsyncStream.makeStream(of: SequencedEvent.self)
        state = Mutex(State(devices: devices, status: status))
    }

    var requests: [Request] { state.withLock { $0.requests } }

    /// What `device.revoke` answers from now on (nil: it succeeds).
    func answerRevoke(_ response: Response?) { state.withLock { $0.revokeAnswer = response } }

    /// The device list changes behind the app's back (another client revoked one); no event is sent.
    func setDevices(_ devices: [Device]) { state.withLock { $0.devices = devices } }

    func send(_ event: Event) {
        let seq = state.withLock { state -> UInt64 in
            state.seq += 1
            return state.seq
        }
        continuation.yield(SequencedEvent(seq: seq, event: event))
    }

    func request(_ request: Request) async throws -> Response {
        state.withLock { $0.requests.append(request) }
        switch request {
        case .deviceList: return .devices(state.withLock { $0.devices })
        case .remoteStatus: return .remoteStatus(state.withLock { $0.status })
        case .deviceRevoke(let id):
            if let answer = state.withLock({ $0.revokeAnswer }) { return answer }
            let remaining = state.withLock { state -> [Device] in
                state.devices.removeAll { $0.id == id }
                return state.devices
            }
            send(.devicesUpdated(remaining))
            return .accepted
        default: return .accepted
        }
    }

    func close() async { continuation.finish() }
}

struct DevicesConnector: DaemonConnecting {
    let link: DevicesLink
    func connect() async throws -> any DaemonLink { link }
}

enum DeviceFixtures {
    static let added = Date(timeIntervalSince1970: 1_700_000_000)
    static let phone = Device(id: "d-00000001", name: "iPhone", publicKey: "a", addedAt: added, lastSeen: added)
    static let laptop = Device(id: "d-00000002", name: "Laptop", publicKey: "b", addedAt: added)
    static let otherPhone = Device(id: "d-00000003", name: "iPhone", publicKey: "c", addedAt: added)
    static let english = Locale(identifier: "en_US")
    static let thisDevice = Device(id: "d-00000009", name: "MacBook", publicKey: "z", addedAt: added, isCurrent: true)
}

// MARK: - Formatting

@MainActor @Suite(.timeLimit(.minutes(1))) struct DevicesPaneModelTests {
    @Test func theCurrentDeviceIsTaggedAndItsRevokeMessageSaysSo() {
        let model = DevicesPaneModel(devices: [D.phone, D.thisDevice], remoteStatus: nil)
        #expect(model.rows.map(\.isCurrent) == [false, true])
        #expect(DevicesPaneModel.thisDeviceText == "This device")
        let message = DevicesPaneModel.revokeMessage(for: D.thisDevice)
        #expect(message.hasPrefix("MacBook loses access immediately and has to pair again."))
        #expect(message.hasSuffix("This is the device you're connected from. Revoking it ends this connection."))
        #expect(DevicesPaneModel.revokeMessage(for: D.phone) == "iPhone loses access immediately and has to pair again.")
    }

    /// #433: each row says what kind of device it is (an icon and a word); a device not seen since the daemon learned
    /// kinds (nil) gets a generic icon and no word.
    @Test func rowsShowTheDeviceKind() {
        let added = Date(timeIntervalSince1970: 0)
        let devices = [ClientKind.ios, .mac, .cli, .test, .tool].map { kind in
            Device(id: "d-\(kind.rawValue)", name: kind.rawValue, publicKey: kind.rawValue, addedAt: added, kind: kind)
        } + [Device(id: "d-old", name: "old", publicKey: "old", addedAt: added)]
        let rows = DevicesPaneModel(devices: devices, remoteStatus: nil).rows
        #expect(rows.map(\.kind) == ["iPhone or iPad", "Mac", "Command line", nil, nil, nil])
        #expect(rows.map(\.symbol) == ["iphone", "laptopcomputer", "terminal", "desktopcomputer", "desktopcomputer", "desktopcomputer"])
    }

    /// #1131: each row carries the device's push state (shared words) and offers a test only while registered.
    @Test func rowsShowThePushState() {
        let added = Date(timeIntervalSince1970: 0)
        let now = Date(timeIntervalSince1970: 7_200)
        let push = DevicePush(registered: true, kinds: [.waiting], muted: false, lastSentAt: now - 3_600, lastResult: .ok)
        let devices = [
            Device(id: "d-1", name: "Phone", publicKey: "a", addedAt: added, push: push),
            Device(id: "d-2", name: "Pad", publicKey: "b", addedAt: added, kind: .ios),
            Device(id: "d-3", name: "Mac", publicKey: "c", addedAt: added, kind: .mac),
        ]
        let locale = Locale(identifier: "en_US_POSIX")
        let rows = DevicesPaneModel(devices: devices, remoteStatus: nil, now: now, locale: locale).rows
        #expect(rows[0].push == PushDeliveryPresentation(push, now: now, locale: locale))
        #expect(rows[0].push?.canTest == true)
        #expect(rows[0].pushAccessibilityID == "device-push-d-1")
        // A phone that hasn't registered says so; a Mac never registers: no push line.
        #expect(rows[1].push?.title == "Not registered for notifications")
        #expect(rows[1].push?.canTest == false)
        #expect(rows[2].push == nil)
    }

    @Test func aDaemonThatDoesNotSayIsNeverCurrent() {
        #expect(DevicesPaneModel(devices: [D.phone], remoteStatus: nil).rows.map(\.isCurrent) == [false])
    }

    @Test func revokingIsRefusedWhileReadOnly() {
        #expect(DevicesPaneModel.canEdit(readOnly: false))
        #expect(!DevicesPaneModel.canEdit(readOnly: true))
    }

    typealias D = DeviceFixtures

    struct StatusCase: Sendable, CustomTestStringConvertible {
        let status: RemoteStatus?
        let text: String
        var testDescription: String { text }
    }

    nonisolated static let statuses: [StatusCase] = [
        StatusCase(status: nil, text: "Remote access status unknown"),
        StatusCase(status: RemoteStatus(enabled: false, listening: [], connections: 0), text: "Remote access off"),
        StatusCase(
            status: RemoteStatus(enabled: true, listening: ["192.168.1.2:7777", "[::1]:7777"], connections: 1),
            text: "Listening on 192.168.1.2:7777, [::1]:7777"
        ),
        StatusCase(
            status: RemoteStatus(enabled: true, listening: [], failure: "Address already in use", connections: 0),
            text: "Address already in use"
        ),
        // A failure wins over a partial bind: the person has to know something is wrong.
        StatusCase(
            status: RemoteStatus(enabled: true, listening: ["127.0.0.1:7777"], failure: "bind 10.0.0.1: refused", connections: 0),
            text: "bind 10.0.0.1: refused"
        ),
        StatusCase(status: RemoteStatus(enabled: true, listening: [], connections: 0), text: "Remote access on, not listening yet"),
    ]

    @Test(arguments: statuses)
    func theStatusLineSaysWhereRemoteAccessStands(_ c: StatusCase) {
        #expect(DevicesPaneModel.statusText(c.status) == c.text)
    }

    @Test func aDeviceNeverSeenSaysSo() {
        #expect(DevicesPaneModel.lastSeenCaption(nil, now: D.added, locale: D.english) == "Last seen never")
    }

    @Test func aDeviceSeenAMomentAgoWasSeenJustNow() {
        let caption = DevicesPaneModel.lastSeenCaption(D.added, now: D.added.addingTimeInterval(20), locale: D.english)
        #expect(caption == "Last seen just now")
    }

    @Test func anOlderLastSeenIsRelative() {
        let caption = DevicesPaneModel.lastSeenCaption(D.added, now: D.added.addingTimeInterval(2 * 86_400), locale: D.english)
        #expect(caption == "Last seen 2 days ago")
    }

    @Test func theAddedCaptionNamesTheDate() {
        let caption = DevicesPaneModel.addedCaption(D.added, locale: D.english, timeZone: TimeZone(identifier: "UTC")!)
        #expect(caption == "Added Nov 14, 2023")
    }

    @Test func theRevokeConfirmationNamesTheDevice() {
        #expect(DevicesPaneModel.revokeMessage(for: D.phone) == "iPhone loses access immediately and has to pair again.")
        #expect(DevicesPaneModel.revokeTitle(for: D.phone) == "Revoke iPhone?")
    }

    @Test func noDevicesIsTheEmptyState() {
        let model = DevicesPaneModel(devices: [], remoteStatus: nil)
        #expect(model.isEmpty)
        #expect(DevicesPaneModel.emptyText == "No paired devices.")
    }

    @Test func remoteAccessOffStillListsPairedDevices() {
        // device.list works with remote disabled: devices stay revocable while the listener is off.
        let model = DevicesPaneModel(devices: [D.phone], remoteStatus: RemoteStatus(enabled: false, listening: [], connections: 0))
        #expect(model.rows.map(\.name) == ["iPhone"])
        #expect(model.status == "Remote access off")
    }

    @Test func rowsAreIdentifiedByNameAndStayUniqueWhenNamesRepeat() {
        let model = DevicesPaneModel(devices: [D.phone, D.laptop, D.otherPhone], remoteStatus: nil)
        let ids = model.rows.map(\.accessibilityID)
        #expect(ids == ["device-row-iPhone", "device-row-Laptop", "device-row-iPhone-d-00000003"])
        #expect(Set(ids).count == ids.count)
    }

    @Test func aConnectedDeviceIsMarkedConnectedAndTheOthersKeepTheirLastSeen() {
        var connected = D.phone
        connected.connected = true
        var disconnected = D.laptop
        disconnected.connected = false
        // `D.otherPhone` has no `connected` (an older daemon): not connected.
        let model = DevicesPaneModel(
            devices: [connected, disconnected, D.otherPhone], remoteStatus: nil, now: D.added, locale: D.english
        )
        #expect(model.rows.map(\.isConnected) == [true, false, false])
        #expect(model.rows[0].connectedAccessibilityID == "device-connected-d-00000001")
        #expect(model.rows[1].lastSeen == "Last seen never")
        #expect(model.rows[2].lastSeen == "Last seen never")
        #expect(DevicesPaneModel.connectedText == "Connected")
    }

    @Test func theSelectionResolvesToAListedDevice() {
        #expect(DevicesPaneModel(devices: [D.phone], remoteStatus: nil, selection: D.phone.id).selected?.id == D.phone.id)
        // A revoked device's selection reads as nothing selected (Revoke disables).
        #expect(DevicesPaneModel(devices: [D.laptop], remoteStatus: nil, selection: D.phone.id).selected == nil)
    }
}

// MARK: - Revoking (against This Mac's store)

@MainActor @Suite(.timeLimit(.minutes(1))) struct DeviceRevokeFlowTests {
    typealias D = DeviceFixtures
    typealias F = HostScopeFixtures

    /// This Mac's store connected to `link`, with its first device list loaded.
    private func connected(_ link: DevicesLink) async throws -> DaemonStore {
        let store = DaemonStore(connector: DevicesConnector(link: link))
        store.start()
        let loaded = await F.eventually { store.remoteStatus != nil }
        try #require(loaded)
        return store
    }

    @Test func cancellingTheConfirmationRevokesNothing() async throws {
        let link = DevicesLink(devices: [D.phone])
        let store = try await connected(link)
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        #expect(flow.pending == D.phone)
        // Cancel: the dialog's binding clears the request and nothing else runs.
        flow.cancel()
        #expect(flow.pending == nil)
        #expect(!link.requests.contains { if case .deviceRevoke = $0 { true } else { false } })
        #expect(store.devices == [D.phone])
        await store.stop()
    }

    /// SwiftUI's order on Revoke: the dialog sets `isPresented` false (the binding cancels) before the button's Task
    /// runs, so the revoke must act on the device the dialog presented, not on `pending`.
    @Test func confirmingAfterTheDialogDismissedStillRevokes() async throws {
        let link = DevicesLink(devices: [D.phone, D.laptop])
        let store = try await connected(link)
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        let presented = try #require(flow.pending)
        flow.cancel()
        await flow.confirm(presented, store: store)
        #expect(flow.pending == nil)
        #expect(flow.errorMessage == nil)
        #expect(link.requests.contains(.deviceRevoke(id: D.phone.id)))
        #expect(await F.eventually { store.devices == [D.laptop] })
        await store.stop()
    }

    @Test func confirmingRevokesAndTheListFollowsTheDevicesEvent() async throws {
        let link = DevicesLink(devices: [D.phone, D.laptop])
        let store = try await connected(link)
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        try await flow.confirm(#require(flow.pending), store: store)
        #expect(flow.pending == nil)
        #expect(flow.errorMessage == nil)
        #expect(link.requests.contains(.deviceRevoke(id: D.phone.id)))
        #expect(await F.eventually { store.devices == [D.laptop] })
        await store.stop()
    }

    @Test func revokingTheLastDeviceLeavesTheEmptyState() async throws {
        let link = DevicesLink(devices: [D.phone])
        let store = try await connected(link)
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        try await flow.confirm(#require(flow.pending), store: store)
        #expect(await F.eventually { store.devices.isEmpty })
        #expect(DevicesPaneModel(devices: store.devices, remoteStatus: store.remoteStatus).isEmpty)
        await store.stop()
    }

    @Test func aFailedRevokeIsShown() async throws {
        let link = DevicesLink(devices: [D.phone])
        link.answerRevoke(.failure(ProtocolError(code: .internalError, message: "disk full")))
        let store = try await connected(link)
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        try await flow.confirm(#require(flow.pending), store: store)
        #expect(flow.errorMessage == "The daemon hit an internal error. (disk full)")
        #expect(store.devices == [D.phone])
        flow.dismissError()
        #expect(flow.errorMessage == nil)
        await store.stop()
    }

    @Test func revokingADeviceThatVanishedSaysSoAndRefreshes() async throws {
        let link = DevicesLink(devices: [D.phone, D.laptop])
        let store = try await connected(link)
        // Another client revoked it; this one hasn't seen the event yet.
        link.setDevices([D.laptop])
        link.answerRevoke(.failure(ProtocolError(code: .notFound, message: "No such device.")))
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        try await flow.confirm(#require(flow.pending), store: store)
        #expect(flow.errorMessage == "iPhone was already removed.")
        #expect(store.devices == [D.laptop])
        await store.stop()
    }

    @Test func revokingWhileDisconnectedIsShown() async throws {
        let store = DaemonStore(connector: F.NeverConnects())
        let flow = DeviceRevokeFlow()
        flow.ask(D.phone)
        try await flow.confirm(#require(flow.pending), store: store)
        #expect(flow.errorMessage == "The connection to the daemon was lost.")
    }
}

// MARK: - Which daemon the pane shows

@MainActor @Suite(.timeLimit(.minutes(1))) struct DevicesPaneSourceTests {
    typealias D = DeviceFixtures
    typealias F = HostScopeFixtures

    @Test func theDeviceListUpdatesLiveFromTheDevicesEvent() async throws {
        let link = DevicesLink(devices: [D.phone])
        let app = AppModel(options: F.options(), hosts: F.hosts(local: DevicesConnector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { DevicesPaneModel(store: app.store).rows.map(\.id) == [D.phone.id] })
        link.send(.devicesUpdated([D.phone, D.laptop]))
        #expect(await F.eventually { DevicesPaneModel(store: app.store).rows.map(\.id) == [D.phone.id, D.laptop.id] })
        await app.hosts.stopAll()
    }

    @Test func theConnectedMarkFollowsTheDevicesEvent() async throws {
        let link = DevicesLink(devices: [D.phone])
        let app = AppModel(options: F.options(), hosts: F.hosts(local: DevicesConnector(link: link)))
        app.hosts.startAll()
        #expect(await F.eventually { DevicesPaneModel(store: app.store).rows.map(\.isConnected) == [false] })
        var connected = D.phone
        connected.connected = true
        link.send(.devicesUpdated([connected]))
        #expect(await F.eventually { DevicesPaneModel(store: app.store).rows.map(\.isConnected) == [true] })
        connected.connected = false
        link.send(.devicesUpdated([connected]))
        #expect(await F.eventually { DevicesPaneModel(store: app.store).rows.map(\.isConnected) == [false] })
        await app.hosts.stopAll()
    }

    @Test func theListFollowsTheStoreItIsGiven() async throws {
        let local = DevicesLink(host: "mac", devices: [D.phone])
        let remote = DevicesLink(host: "studio", devices: [D.laptop])
        let registry = HostRegistry(file: F.directory().appending(path: "hosts.json"), secrets: InMemorySecretStore())
        let hosts = HostsStore(
            local: DevicesConnector(link: local), registry: registry, backoff: Backoff(initial: .seconds(60), maximum: .seconds(60))
        ) { _, _ in DevicesConnector(link: remote) }
        let app = AppModel(options: F.options(), hosts: hosts)
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        app.hostAdded(studio)
        hosts.startAll()
        #expect(await F.eventually { studio.store.devices == [D.laptop] && app.store.devices == [D.phone] })
        // The pane reads the store of the host Settings shows.
        #expect(DevicesPaneModel(store: app.store).rows.map(\.id) == [D.phone.id])
        #expect(DevicesPaneModel(store: studio.store).rows.map(\.id) == [D.laptop.id])
        await hosts.stopAll()
    }
}
