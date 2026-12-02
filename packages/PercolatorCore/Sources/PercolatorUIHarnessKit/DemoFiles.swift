import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The demo world's fixture project files (#1182), all made from `DemoWorld`: what each project's repo holds at its
/// first commit, the Goose Alarm app's sources, the Plant Therapist page and the goose picture.
enum DemoFiles {
    /// Relative path -> contents of `project`'s repo at its first commit.
    static func repo(_ project: DemoWorld.Project, world: DemoWorld) -> [String: Data] {
        var files = ["README.md": Data("# \(project.name)\n".utf8)]
        switch project.kind {
        case .iosApp:
            files["Sources/HonkEngine.swift"] = Data(honkEngine(maxHonk: world.goose.maxHonk - 1).utf8)
            files["Sources/GooseAlarmApp.swift"] = Data(app(world.goose).utf8)
            files[world.diff.image] = goosePNG(size: world.diff.smallSize)
        case .webApp:
            if let page = project.page { files["index.html"] = Data(html(page).utf8) }
        case nil:
            files["notes.txt"] = Data("Nothing to see here yet.\n".utf8)
        }
        return files
    }

    /// `HonkEngine.swift`: the line the louder-honk turn's Edit changes (`maxHonk`).
    static func honkEngine(maxHonk: Int) -> String {
        "struct HonkEngine {\n    static let maxHonk = \(maxHonk)\n}\n"
    }

    /// `files` with every Edit step of `turn` applied (`file_path` relative to the repo): what the session's worktree
    /// holds after its turn. An edit whose `old_string` isn't in the file is left out (`DemoWorldTests` pins none is).
    static func applyingEdits(of turn: DemoWorld.Turn?, to files: [String: Data]) -> [String: Data] {
        var files = files
        for step in turn?.steps ?? [] where step.tool == "Edit" {
            guard let path = step.input["file_path"]?.stringValue, let old = step.input["old_string"]?.stringValue,
                  let new = step.input["new_string"]?.stringValue, let data = files[path] else { continue }
            let text = String(decoding: data, as: UTF8.self)
            guard let range = text.range(of: old) else { continue }
            files[path] = Data(text.replacingCharacters(in: range, with: new).utf8)
        }
        return files
    }

    /// Three screens: the alarm (time, honk level, Snooze / I'm up), the snooze shame, the good morning.
    static func app(_ goose: DemoWorld.Goose) -> String {
        """
        import SwiftUI
        import UIKit

        @main
        struct GooseAlarmApp: App {
            var body: some Scene { WindowGroup { AlarmView() } }
        }

        enum Screen { case alarm, snoozed, awake }

        struct AlarmView: View {
            @State private var screen = Screen.alarm
            @State private var honk = \(goose.honkLevel).0

            var body: some View {
                VStack(spacing: 24) {
                    switch screen {
                    case .alarm:
                        Text("\(swiftLiteral(goose.alarm))").font(.system(size: 96, weight: .bold, design: .rounded)).monospacedDigit()
                        if let goose = UIImage(named: "goose.png") {
                            Image(uiImage: goose).resizable().scaledToFit().frame(width: 160, height: 160)
                        }
                        VStack(spacing: 8) {
                            Text("Honk level \\(Int(honk)) of \\(HonkEngine.maxHonk)").font(.headline)
                            Slider(value: $honk, in: 0...Double(HonkEngine.maxHonk), step: 1).tint(.orange)
                        }
                        .padding(.horizontal, 32)
                        HStack(spacing: 16) {
                            Button("\(swiftLiteral(goose.snooze))") { screen = .snoozed }.buttonStyle(.bordered)
                            Button("\(swiftLiteral(goose.awake))") { screen = .awake }.buttonStyle(.borderedProminent)
                        }
                        .controlSize(.large).tint(.orange)
                    case .snoozed:
                        Text("The goose is disappointed.").font(.title.bold())
                        Button("\(swiftLiteral(goose.awake))") { screen = .awake }.buttonStyle(.borderedProminent).tint(.orange)
                    case .awake:
                        Text("Good morning.").font(.largeTitle.bold())
                        Button("Back") { screen = .alarm }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.orange.opacity(0.08))
            }
        }

        """
    }

    /// A Swift string literal's contents for `text`.
    static func swiftLiteral(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// The Goose Alarm bundle's `Info.plist`.
    static func infoPlist(bundleID: String, sdkVersion: String) throws -> Data {
        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID, "CFBundleExecutable": "GooseAlarm", "CFBundleName": "Goose Alarm",
            "CFBundleDisplayName": "Goose Alarm", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1", "MinimumOSVersion": sdkVersion, "CFBundleSupportedPlatforms": ["iPhoneSimulator"],
            "UIDeviceFamily": [1], "UILaunchScreen": [String: Any](), "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": false],
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// The Plant Therapist page: the question and one button per answer; a pick is remembered in `localStorage`.
    static func html(_ page: DemoWorld.Page) -> String {
        let buttons = page.answers.map { "<button>\(escaped($0))</button>" }.joined(separator: "\n      ")
        return """
        <!doctype html>
        <html lang="en">
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1">
          <title>\(escaped(page.title))</title>
          <style>
            :root { color-scheme: light dark; font-family: -apple-system, system-ui, sans-serif; }
            body { margin: 0; min-height: 100vh; display: grid; place-items: center; background: #EBFBEE; color: #1B4332; }
            @media (prefers-color-scheme: dark) { body { background: #10261A; color: #D3F9D8; } }
            main { text-align: center; padding: 32px; }
            .fern { font-size: 72px; }
            h1 { font-size: 28px; margin: 12px 0 24px; }
            .answers { display: flex; gap: 12px; justify-content: center; flex-wrap: wrap; }
            button { font: inherit; font-size: 17px; padding: 10px 20px; border-radius: 999px; border: 1px solid #2F9E44;
                     background: transparent; color: inherit; cursor: pointer; }
            button.picked { background: #2F9E44; color: white; }
          </style>
        </head>
        <body>
          <main>
            <div class="fern" aria-hidden="true">🌿</div>
            <h1>\(escaped(page.question))</h1>
            <div class="answers">
              \(buttons)
            </div>
          </main>
          <script>
            const buttons = [...document.querySelectorAll('button')];
            const show = (name) => buttons.forEach((b) => b.classList.toggle('picked', b.textContent === name));
            show(localStorage.getItem('fern'));
            buttons.forEach((b) => b.addEventListener('click', () => { localStorage.setItem('fern', b.textContent); show(b.textContent); }));
          </script>
        </body>
        </html>

        """
    }

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// A `size`-point square PNG of a goose (white body, orange beak and feet) on transparency.
    static func goosePNG(size: Int) -> Data {
        let side = CGFloat(size)
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        context.scaleBy(x: side / 100, y: side / 100)
        let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        let outline = CGColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 1)
        let orange = CGColor(red: 0.91, green: 0.35, blue: 0.05, alpha: 1)
        context.setLineWidth(2.5)
        // Feet, body, neck, head (y up).
        context.setFillColor(orange)
        context.fill([CGRect(x: 38, y: 8, width: 6, height: 14), CGRect(x: 54, y: 8, width: 6, height: 14)])
        for shape in [CGRect(x: 18, y: 18, width: 62, height: 40), CGRect(x: 58, y: 40, width: 12, height: 34), CGRect(x: 54, y: 68, width: 24, height: 22)] {
            context.setFillColor(white)
            context.setStrokeColor(outline)
            context.addEllipse(in: shape)
            context.drawPath(using: .fillStroke)
        }
        context.setFillColor(orange)
        context.move(to: CGPoint(x: 76, y: 82))
        context.addLine(to: CGPoint(x: 94, y: 78))
        context.addLine(to: CGPoint(x: 76, y: 74))
        context.fillPath()
        context.setFillColor(outline)
        context.fillEllipse(in: CGRect(x: 66, y: 79, width: 4, height: 4))
        guard let image = context.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return data as Data
    }
}
