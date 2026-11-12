import Synchronization

/// The device name a `HostsStore`'s remote connectors are made with (`HostsStore.deviceName`): read once per connector.
final class DeviceNameHolder: Sendable {
    private let name: Mutex<String>

    init(_ name: String) {
        self.name = Mutex(name)
    }

    var value: String {
        get { name.withLock { $0 } }
        set { name.withLock { $0 = newValue } }
    }
}
