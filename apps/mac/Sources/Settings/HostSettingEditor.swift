import Foundation
import Observation
import PercolatorProtocol
import PercolatorUI

/// The write path of a host settings pane (Build queue, Session naming): one setting at a time to the host
/// (`host.setSetting`), refused while the pane is read-only. A refusal keeps the message in `errorMessage` and bumps
/// `refreshToken`, which the pane uses to rebuild its controls so they snap back to the value the host holds (the new
/// value of a success arrives by event). A success never touches `errorMessage` (a late success must not dismiss an alert the
/// user hasn't read; the alert's OK clears it). `isWriting` is true while a write is in flight: panes disable list edits
/// meanwhile, since those build the next list from the last rendered one.
@MainActor @Observable
final class HostSettingEditor {
    typealias Writer = @MainActor (String, HostSettingValue) async throws -> Void

    private let write: Writer
    var errorMessage: String?
    private(set) var refreshToken = 0
    private var inFlight = 0
    var isWriting: Bool { inFlight > 0 }

    init(write: @escaping Writer) { self.write = write }

    /// True when the host took the write.
    @discardableResult
    func set(_ key: String, _ value: HostSettingValue, readOnly: Bool) async -> Bool {
        guard !readOnly else {
            refreshToken += 1
            return false
        }
        inFlight += 1
        defer { inFlight -= 1 }
        do {
            try await write(key, value)
            return true
        } catch {
            errorMessage = ErrorMessage.text(for: error)
            refreshToken += 1
            return false
        }
    }

    /// An edit the client refused before sending: shows why and, unless `resetControls` is false (the user's typed text
    /// must survive), snaps the controls back.
    func refuse(_ message: String, resetControls: Bool = true) {
        errorMessage = message
        if resetControls { refreshToken += 1 }
    }
}
