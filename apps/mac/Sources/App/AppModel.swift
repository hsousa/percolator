import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// App-wide state shared by every window: the launch options and the one daemon store. Tasks 11 and 12 add trust and
/// the LaunchAgent launcher.
@MainActor @Observable
final class AppModel {
    let options: LaunchOptions
    let store: DaemonStore

    init(options: LaunchOptions = LaunchOptions()) {
        self.options = options
        store = DaemonStore(connector: SocketConnector(socket: PercolatorHome.socket()))
    }

    func start() {
        store.start()
    }
}
