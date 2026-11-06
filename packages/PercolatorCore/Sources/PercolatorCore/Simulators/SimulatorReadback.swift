import Foundation
import PercolatorProtocol

/// Reads a device's current settings back: simctl `ui` getters and, with the `axSettings` capability, the worker's
/// `axStatus`. Every value is accepted only from its allow-list; anything else (failure, sentinel, garbage) leaves the
/// field nil. `location` has no getter: `SimulatorService` records what it set.
enum SimulatorReadback {
    /// simctl `ui <udid> content_size` categories (`simctl help ui`; it also prints `unknown`/`unsupported`, refused).
    static let contentSizes: Set<String> = [
        "extra-small", "small", "medium", "large", "extra-large", "extra-extra-large", "extra-extra-extra-large",
        "accessibility-medium", "accessibility-large", "accessibility-extra-large", "accessibility-extra-extra-large",
        "accessibility-extra-extra-extra-large",
    ]
    static let onOff: Set<String> = ["on", "off"]
    static let colorFilters: Set<String> = ["none", "grayscale", "protanopia", "deuteranopia", "tritanopia"]
    /// The `axStatus` keys read back (`liquidGlass` has no status).
    static let axKeys: [SimulatorSetting] = [.reduceMotion, .reduceTransparency, .buttonShapes, .voiceOver, .colorFilter]
    /// Longest getter output looked at; a getter prints one short word.
    static let maxOutputBytes = 4096
    /// How long a service read waits for `axStatus` before answering without it (the worker's own budget covers a cold
    /// helper compile, minutes). The request is never cancelled: `SimulatorService` applies its reply when it lands.
    static let axBudget: Duration = .seconds(10)

    /// simctl getters plus, with `axSettings`, an unbounded `axStatus` (the worker's own budget). Never throws.
    static func read(udid: String, simctl: any SimctlRunning, worker: (any SimWorking)?, axSettings: Bool) async -> SimulatorSettingValues {
        async let simctlValues = simctlValues(udid: udid, simctl: simctl)
        async let status = axSettings ? axStatus(worker) : nil
        var values = await simctlValues
        if let status = await status { applyAX(status, to: &values) }
        return values
    }

    /// The three simctl `ui` getters, run concurrently; AX fields nil.
    static func simctlValues(udid: String, simctl: any SimctlRunning) async -> SimulatorSettingValues {
        async let appearance = getter(simctl, udid, "appearance")
        async let contentSize = getter(simctl, udid, "content_size")
        async let contrast = getter(simctl, udid, "increase_contrast")
        var values = SimulatorSettingValues()
        values.appearance = await appearance.flatMap { ["light", "dark"].contains($0) ? $0 : nil }
        values.contentSize = await contentSize.flatMap { contentSizes.contains($0) ? $0 : nil }
        values.increaseContrast = await contrast.flatMap { ["enabled": "on", "disabled": "off"][$0] }
        return values
    }

    /// The worker's ok `axStatus` result; nil on ok:false or a throw (fused, crashed, timed out, cancelled).
    static func axStatus(_ worker: (any SimWorking)?) async -> [String: String]? {
        guard let reply = try? await worker?.send(SimWorkerRequest(op: "axStatus", args: [:])), reply.ok else { return nil }
        return reply.result ?? [:]
    }

    /// Sets every AX field from an `axStatus` result (allow-listed; missing/unknown → nil).
    static func applyAX(_ status: [String: String], to values: inout SimulatorSettingValues) {
        for key in axKeys { setAX(key, status[key.rawValue], in: &values) }
    }

    /// One AX field, allow-listed (an invalid value → nil). Settings without a read-back field are ignored.
    static func setAX(_ key: SimulatorSetting, _ value: String?, in values: inout SimulatorSettingValues) {
        let allowed = key == .colorFilter ? colorFilters : onOff
        let value = value.flatMap { allowed.contains($0) ? $0 : nil }
        switch key {
        case .reduceMotion: values.reduceMotion = value
        case .reduceTransparency: values.reduceTransparency = value
        case .buttonShapes: values.buttonShapes = value
        case .voiceOver: values.voiceOver = value
        case .colorFilter: values.colorFilter = value
        default: break
        }
    }

    /// Copies the AX fields of `source` into `values`.
    static func copyAX(from source: SimulatorSettingValues, to values: inout SimulatorSettingValues) {
        for key in axKeys { setAX(key, source[key], in: &values) }
    }

    /// First non-empty line, whitespace-trimmed; nil for empty, non-UTF-8 or over `maxOutputBytes` output.
    static func firstLine(_ data: Data) -> String? {
        guard data.count <= maxOutputBytes, let text = String(data: data, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    private static func getter(_ simctl: any SimctlRunning, _ udid: String, _ option: String) async -> String? {
        guard let data = try? await simctl.run(["ui", udid, option]) else { return nil }
        return firstLine(data)
    }
}
