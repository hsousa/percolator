import Foundation

/// The demo scene's real simulator (#1182): the Goose Alarm app compiled from a session's checkout (`swiftc` for the
/// simulator SDK, ad-hoc signed), a device the harness creates for the scene, booted with the app running. The harness
/// owns the device: `delete` removes it when the scene stops. Runs `/usr/bin/xcrun` directly (never the xcslot shims:
/// one small compile, a device no queue knows).
struct DemoSimulator: Sendable {
    let udid: String

    /// Builds the app from `checkout` into `buildDirectory` and returns the `.app`.
    static func buildApp(from checkout: URL, into buildDirectory: URL, world: DemoWorld) async throws -> URL {
        let app = buildDirectory.appending(path: "GooseAlarm.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let sdkVersion = deploymentTarget(sdkVersion: try await run(["/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]))
        let sources = try FileManager.default.contentsOfDirectory(atPath: checkout.appending(path: "Sources").path)
            .filter { $0.hasSuffix(".swift") }.sorted().map { checkout.appending(path: "Sources/\($0)").path }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        _ = try await run(
            ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "swiftc", "-parse-as-library", "-O",
             "-target", "\(arch)-apple-ios\(sdkVersion)-simulator", "-o", app.appending(path: "GooseAlarm").path] + sources)
        try DemoFiles.infoPlist(bundleID: world.simulator.bundleID, sdkVersion: sdkVersion).write(to: app.appending(path: "Info.plist"))
        let image = checkout.appending(path: world.diff.image)
        try FileManager.default.copyItem(at: image, to: app.appending(path: image.lastPathComponent))
        for icon in DemoFiles.appIcons {
            try GooseArt.iconPNG(size: icon.size).write(to: app.appending(path: icon.name))
        }
        _ = try await run(["/usr/bin/codesign", "--force", "--sign", "-", app.path])
        return app
    }

    /// A new iPhone (the newest Pro type this Xcode has), booted, its status bar at 9:41, `app` installed and launched.
    static func create(name: String, app: URL, bundleID: String) async throws -> DemoSimulator {
        let types = try await run(["/usr/bin/xcrun", "simctl", "list", "devicetypes", "-j"])
        guard let type = phoneType(inDeviceTypesJSON: Data(types.utf8)) else {
            throw FixtureError.unexpectedResponse("simctl: no iPhone device type")
        }
        let udid = try await run(["/usr/bin/xcrun", "simctl", "create", name, type]).trimmingCharacters(in: .whitespacesAndNewlines)
        let device = DemoSimulator(udid: udid)
        do {
            _ = try await run(["/usr/bin/xcrun", "simctl", "boot", udid])
            _ = try await run(["/usr/bin/xcrun", "simctl", "bootstatus", udid, "-b"])
            _ = try await run(["/usr/bin/xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryLevel", "100",
                               "--cellularBars", "4", "--wifiBars", "3"])
            _ = try await run(["/usr/bin/xcrun", "simctl", "install", udid, app.path])
            _ = try await run(["/usr/bin/xcrun", "simctl", "launch", udid, bundleID])
        } catch {
            await device.delete()
            throw error
        }
        return device
    }

    /// Shuts the device down and deletes it; failures ignored (it may already be gone).
    func delete() async {
        _ = try? await Self.run(["/usr/bin/xcrun", "simctl", "shutdown", udid])
        _ = try? await Self.run(["/usr/bin/xcrun", "simctl", "delete", udid])
    }

    /// The SDK's major version, `.0`: a runtime older than the SDK's point release (SDK 27.2, runtime 27.0) still installs it.
    static func deploymentTarget(sdkVersion: String) -> String {
        let major = sdkVersion.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".").first.map(String.init) ?? ""
        return "\(major.isEmpty ? "27" : major).0"
    }

    /// The last available iPhone "Pro" type (not Max) in `simctl list devicetypes -j`, else the last iPhone.
    static func phoneType(inDeviceTypesJSON data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let types = root["devicetypes"] as? [[String: Any]] else { return nil }
        let phones = types.compactMap { type -> (name: String, id: String)? in
            guard let name = type["name"] as? String, let id = type["identifier"] as? String, name.hasPrefix("iPhone") else { return nil }
            return (name, id)
        }
        return (phones.last { $0.name.hasSuffix(" Pro") } ?? phones.last)?.id
    }

    /// Runs `arguments` (absolute executable first) and returns its standard output (`simctl` warns on standard error);
    /// a non-zero exit throws with both.
    static func run(_ arguments: [String]) async throws -> String {
        let (status, output, errors) = try await OffPool.run { () throws -> (Int32, String, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = Array(arguments.dropFirst())
            let errorFile = FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID().uuidString).stderr")
            FileManager.default.createFile(atPath: errorFile.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: errorFile) }
            let errorHandle = try FileHandle(forWritingTo: errorFile)
            defer { try? errorHandle.close() }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errorHandle
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let errors = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
            return (process.terminationStatus, String(decoding: data, as: UTF8.self), errors)
        }
        guard status == 0 else {
            throw FixtureError.unexpectedResponse("\(arguments.joined(separator: " ")) exited \(status): \(output)\(errors)")
        }
        return output
    }
}
