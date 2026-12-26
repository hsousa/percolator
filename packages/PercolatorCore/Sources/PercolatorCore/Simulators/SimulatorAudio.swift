import CoreAudio
import Foundation
import os
import Synchronization

/// One process Core Audio knows: its object lives as long as the process does its audio.
struct AudioProcess: Sendable, Hashable {
    var object: UInt32
    var pid: Int32
}

/// A muted process: its sound is back once released (or once the daemon is gone).
protocol SimulatorMute: Sendable {
    /// Idempotent. Blocking.
    func release()
}

enum AudioChange: Sendable {
    case processes
    /// The audio server started again: every object and mute made before is gone.
    case restarted
}

/// The host's Core Audio as the muting reads it (#1612). Blocking, but for `changes`. Tests inject a fake.
protocol SimulatorAudio: Sendable {
    /// nil when Core Audio couldn't say.
    func processes() -> [AudioProcess]?
    /// What changed since the last element read; ends when its consumer does.
    func changes() -> AsyncStream<AudioChange>
    func mute(_ process: AudioProcess) throws -> any SimulatorMute
}

/// A muting process tap in a private aggregate device per process. The tap alone mutes nothing; the device needs no IO
/// (listening tests, macOS 27.3: `docs/internals/simulators.md` Muting). Nothing here reads the sound.
struct CoreAudioSimulators: SimulatorAudio {
    struct Failure: Error, CustomStringConvertible {
        var step: String
        var status: OSStatus
        var description: String { "\(step) failed (\(status))" }
    }

    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    func processes() -> [AudioProcess]? {
        var address = Self.address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(Self.system, &address, 0, nil, &size) == noErr else { return nil }
        guard size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(Self.system, &address, 0, nil, &size, &objects) == noErr else { return nil }
        return objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size).compactMap { object in
            var address = Self.address(kAudioProcessPropertyPID)
            var pid: pid_t = -1
            var size = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid) == noErr, pid > 0 else { return nil }
            return AudioProcess(object: object, pid: pid)
        }
    }

    func changes() -> AsyncStream<AudioChange> {
        // Unbounded: a `restarted` must not be dropped for a newer `processes`; the consumer takes each at once.
        AsyncStream { continuation in
            let queue = DispatchQueue(label: "dev.percolator.daemon.simulator-audio")
            let listened: [(AudioObjectPropertySelector, AudioChange)] = [
                (kAudioHardwarePropertyProcessObjectList, .processes), (kAudioHardwarePropertyServiceRestarted, .restarted),
            ]
            let listeners = listened.map { selector, change in
                Listener(selector: selector, queue: queue) { continuation.yield(change) }
            }
            continuation.onTermination = { _ in listeners.forEach { $0.remove() } }
        }
    }

    /// A property listener of the system object, removed with the very block it was added with.
    private final class Listener: @unchecked Sendable {
        // Immutable after init; Core Audio calls the block on `queue`.
        private let selector: AudioObjectPropertySelector
        private let queue: DispatchQueue
        private let block: AudioObjectPropertyListenerBlock

        init(selector: AudioObjectPropertySelector, queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
            self.selector = selector
            self.queue = queue
            block = { _, _ in changed() }
            var address = CoreAudioSimulators.address(selector)
            AudioObjectAddPropertyListenerBlock(CoreAudioSimulators.system, &address, queue, block)
        }

        func remove() {
            var address = CoreAudioSimulators.address(selector)
            AudioObjectRemovePropertyListenerBlock(CoreAudioSimulators.system, &address, queue, block)
        }
    }

    func mute(_ process: AudioProcess) throws -> any SimulatorMute {
        let description = CATapDescription(stereoMixdownOfProcesses: [process.object])
        description.name = "Percolator simulator mute"
        description.muteBehavior = .muted
        description.isPrivate = true
        var tap = AudioObjectID(kAudioObjectUnknown)
        let made = AudioHardwareCreateProcessTap(description, &tap)
        guard made == noErr else { throw Failure(step: "Making the tap", status: made) }
        // Only the tap in it: no device of the person's is opened.
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Percolator simulator mute", kAudioAggregateDeviceUIDKey: "dev.percolator.mute.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        var device = AudioObjectID(kAudioObjectUnknown)
        let grouped = AudioHardwareCreateAggregateDevice(composition as CFDictionary, &device)
        guard grouped == noErr else {
            AudioHardwareDestroyProcessTap(tap)
            throw Failure(step: "Making the aggregate device", status: grouped)
        }
        return Mute(tap: tap, device: device)
    }

    private final class Mute: SimulatorMute {
        private let objects: Mutex<(tap: AudioObjectID, device: AudioObjectID)?>

        init(tap: AudioObjectID, device: AudioObjectID) { objects = Mutex((tap, device)) }
        deinit { release() }

        func release() {
            guard let objects = objects.withLock({ objects in
                defer { objects = nil }
                return objects
            }) else { return }
            AudioHardwareDestroyAggregateDevice(objects.device)
            AudioHardwareDestroyProcessTap(objects.tap)
        }
    }
}
