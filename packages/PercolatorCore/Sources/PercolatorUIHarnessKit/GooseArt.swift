import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The Goose Alarm mascot (#1208), drawn once here: five poses on a 100-point grid (y down), each a list of layers of
/// SVG path data. Everything that shows the goose is made from it: the app's `Goose.swift` (`swiftSource`), the diff
/// picture (`png`) and the app icon (`iconPNG`). Edit the art here, render it at several sizes, light and dark.
enum GooseArt {
    enum Pose: String, CaseIterable, Sendable {
        /// Standing, content: the alarm list's header, the diff picture, the icon.
        case idle
        /// Half-lidded, frowning: the snooze-shame screen and the Shame tab.
        case sideEye
        /// Beak wide open, eyes squeezed, a wing up: the ringing alarm, a high honk level.
        case honk
        /// Both wings up, eyes smiling: good morning.
        case flap
        /// Sitting, head down, eyes closed: no alarms, honk level 0.
        case sleep
    }

    /// The palette: ink outline, white feathers with cool shading, orange beak and legs, teal accents (Percolator's).
    enum Ink: String, CaseIterable, Sendable {
        case ink, feather, shade, wing, farWing, beak, leg, mouth, tongue, blush, teal

        /// 0xRRGGBB.
        var rgb: UInt32 {
            switch self {
            case .ink: 0x2E2B38
            case .feather: 0xFFFFFF
            case .shade: 0xE9EEF3
            case .wing: 0xEEF2F6
            case .farWing: 0xDDE4EB
            case .beak: 0xF7931E
            case .leg: 0xF5882A
            case .mouth: 0x8E2A33
            case .tongue: 0xF27A86
            case .blush: 0xFF8F80
            case .teal: 0x14A3A0
            }
        }

        var components: (red: Double, green: Double, blue: Double) {
            (Double((rgb >> 16) & 0xFF) / 255, Double((rgb >> 8) & 0xFF) / 255, Double(rgb & 0xFF) / 255)
        }
    }

    /// One shape, filled then stroked (round caps and joins), at `opacity`.
    struct Layer: Sendable {
        var shape: GooseShape
        var fill: Ink?
        var stroke: Ink?
        var width: Double
        var opacity: Double

        func transformed(scale: Double, dx: Double, dy: Double) -> Layer {
            var layer = self
            layer.shape = shape.transformed(scale: scale, dx: dx, dy: dy)
            layer.width *= scale
            return layer
        }
    }

    // MARK: The poses

    static func layers(_ pose: Pose) -> [Layer] {
        switch pose {
        case .idle:
            [legs, feet, tuft, beak, bodyFill, bodyShade, bodyOutline, foldedWing, foldedWingLines,
             line("M82 20.5 C85 22 89 22 93 20.5", 1.6), eye, glint(73.3, 13.5, 1.3), blush(0.45)]
        case .sideEye:
            [legs, feet, tuft, beak, bodyFill, bodyShade, bodyOutline, foldedWing, foldedWingLines,
             line("M82 21.5 C85 20 89 20 93 21.8", 1.6), eye, glint(70.4, 16.4, 1.2),
             shape("M67.9 13.2 L76.1 15.4 C76.1 12.2 74.6 10.4 72 10.4 C69.6 10.4 68 11.6 67.9 13.2 Z", fill: .feather),
             line("M67.8 13.2 L76.2 15.5", 2)]
        case .honk:
            [legs, feet, tuft,
             shape("M77 16 L96 7 L93 31 L77 26 Z", fill: .mouth, stroke: .ink, width: 2.4),
             shape("M80 25 C84 23.5 88 24.5 91 28 C86 28.5 82 27.5 80 25 Z", fill: .tongue),
             shape("M76 11 C84 7 92 4 98 5 C98 9 95 12 88 15 C84 17 80 18 77 19 Z", fill: .beak, stroke: .ink, width: 2.4),
             shape("M77 24 C82 25 89 28 94 32 C92 35 86 34 80 31 C78 30 76 28 76 27 Z", fill: .beak, stroke: .ink, width: 2.4),
             bodyFill, bodyShade, bodyOutline, raisedWing, raisedWingLines,
             line("M68.5 11.5 L75 15 L68.5 18.5", 2.2),
             shape(ellipse(73.5, 24, 3.4, 2), fill: .blush, opacity: 0.6),
            ].map { $0.transformed(scale: 0.95, dx: -5, dy: 4) }
                + [line("M90 6 L96 1 M94 16 L100 15 M91 26 L97 30", 2.6, ink: .beak)]
        case .flap:
            [legs, feet, tuft,
             shape("M58 52 C54 42 46 33 38 27 C34 24 31 20 30 15 C26 24 27 34 33 42 C39 50 50 56 58 52 Z",
                   fill: .farWing, stroke: .ink, width: 2.4),
             shape("M78 19 L94 19 L90 28 L78 27 Z", fill: .mouth, stroke: .ink, width: 2.4),
             shape("M76 12 C84 11 92 14 96 19 C93 21 88 21 82 21 C80 21 78 21 77 21 Z", fill: .beak, stroke: .ink, width: 2.4),
             shape("M77 25 C82 25 88 25 92 26 C90 30 84 31 78 30 Z", fill: .beak, stroke: .ink, width: 2.4),
             bodyFill, bodyShade, bodyOutline, raisedWing, raisedWingLines,
             line("M68.5 16 C69.5 12.6 74.5 12.6 75.5 16", 2.2),
             shape(ellipse(73.5, 23.5, 3.4, 2), fill: .blush, opacity: 0.6),
             line("M88 4 L88 12 M84 8 L92 8 M14 22 L14 28 M11 25 L17 25", 2.2, ink: .teal)]
        case .sleep:
            // Body, neck and head stroked twice as wide first, then filled: one outline around the three.
            [shape("M61 29 C60 26 61.5 24 64.5 24 C63.5 26 64 27.5 65.5 28.5 C66 26 68 25 70.5 25.5 C69 27 68.5 28.5 69 30 Z",
                   fill: .feather, stroke: .ink, width: 2.4),
             shape("M75 37 C82 38 88 43 90 49 C86 51 80 50 75 46 Z", fill: .beak, stroke: .ink, width: 2.4)]
                + sleepingSilhouette.map { shape($0, stroke: .ink, width: 4.8) }
                + sleepingSilhouette.map { shape($0, fill: .feather) }
                + [shape("M20 78 C32 88 62 88 80 76 C78 84 70 88.5 56 88.5 C42 88.5 30 86 24 82 Z", fill: .shade),
                   shape("M65 69 C63 61 50 59 38 62 C30 64 24 66 19 65 C22 70 28 75 36 78 C46 82 60 79 65 69 Z",
                         fill: .wing, stroke: .ink, width: 2.2),
                   line("M30 69 C36 72 42 73 48 72 M36 75 C42 77 48 77 53 76", 1.6, opacity: 0.35),
                   line("M66.5 37 C68.5 40.5 72.5 40.5 74.5 37", 2.2),
                   shape(ellipse(71, 44, 3.2, 1.9), fill: .blush, opacity: 0.45),
                   line("M82 12 L91 12 L82 21 L91 21 M78 26 L84 26 L78 32 L84 32", 2.4, ink: .teal)]
        }
    }

    private static let body = "M6 44 C12 49 20 52 32 52 C42 52 48 50 52 44 C55 39 54 33 53 26 C52 13 59 5 68 5 C76 5 81 11 81 18 "
        + "L81 24 C78 29 72 32 70 38 C68 44 70 50 76 56 C84 64 82 76 72 81 C62 86 38 86 28 81 C18 76 14 66 16 60 C9 57 5 51 6 44 Z"
    private static let legs = shape("M43 79 L47 79 L47 89 L43 89 Z M55 79 L59 79 L59 89 L55 89 Z", fill: .leg, stroke: .ink, width: 2.4)
    private static let feet = shape("M37 93 C37 90 40 88 45 88 C50 88 53 90 53 93 Z M51 93 C51 90 54 88 59 88 C64 88 67 90 67 93 Z",
                                    fill: .leg, stroke: .ink, width: 2.4)
    private static let tuft = shape("M63 7 C62 4 63.5 2 66.5 2 C65.5 4 66 5.5 67.5 6.5 C68 4 70 3 72.5 3.5 C71 5 70.5 6.5 71 8 Z",
                                    fill: .feather, stroke: .ink, width: 2.4)
    private static let beak = shape("M76 12 C84 11 92 14 96 19 C96 22 93 24 88 25 C84 27 79 28 75 27 Z", fill: .beak, stroke: .ink, width: 2.4)
    private static let bodyFill = shape(body, fill: .feather)
    private static let bodyShade = shape("M20 70 C30 80 58 82 78 69 C76 77 69 82 58 84 C46 86 32 84 25 79 C22 76 21 73 20 70 Z", fill: .shade)
    private static let bodyOutline = shape(body, stroke: .ink, width: 2.4)
    private static let foldedWing = shape("M65 63 C63 55 50 53 38 56 C30 58 24 60 19 59 C22 64 28 69 36 72 C46 76 60 73 65 63 Z",
                                          fill: .wing, stroke: .ink, width: 2.2)
    private static let foldedWingLines = line("M30 63 C36 66 42 67 48 66 M36 69 C42 71 48 71 53 70", 1.6, opacity: 0.35)
    private static let raisedWing = shape("M63 60 C60 50 48 44 36 42 C28 41 22 38 18 34 C19 42 24 50 32 56 C42 64 58 68 63 60 Z",
                                          fill: .wing, stroke: .ink, width: 2.2)
    private static let raisedWingLines = line("M28 47 C34 51 40 53 46 53 M36 56 C42 59 48 60 53 60", 1.6, opacity: 0.35)
    private static let eye = shape(ellipse(72, 15, 3.3, 3.9), fill: .ink)
    private static let sleepingSilhouette = [
        "M6 50 C12 55 20 58 32 58 C44 58 52 54 60 52 C72 50 82 58 82 72 C82 82 72 90 56 90 C40 90 28 88 22 82 C16 76 14 70 16 66 C9 63 5 57 6 50 Z",
        "M56 58 C56 50 57 44 60 40 L76 42 C78 48 79 54 80 62 Z",
        ellipse(66, 38, 12.5, 11.5),
    ]

    private static func glint(_ x: Double, _ y: Double, _ radius: Double) -> Layer {
        shape(ellipse(x, y, radius, radius), fill: .feather)
    }

    private static func blush(_ opacity: Double) -> Layer {
        shape(ellipse(73.5, 23.5, 3.4, 2), fill: .blush, opacity: opacity)
    }

    private static func line(_ svg: String, _ width: Double, ink: Ink = .ink, opacity: Double = 1) -> Layer {
        shape(svg, stroke: ink, width: width, opacity: opacity)
    }

    /// The art is checked in: a shape that doesn't read is a programming error (`everyPoseIsDrawnOnTheGrid`).
    private static func shape(_ svg: String, fill: Ink? = nil, stroke: Ink? = nil, width: Double = 0, opacity: Double = 1) -> Layer {
        guard let shape = GooseShape(svg: svg) else { preconditionFailure("unreadable goose path: \(svg)") }
        return Layer(shape: shape, fill: fill, stroke: stroke, width: width, opacity: opacity)
    }

    /// An ellipse as four cubic curves (path data), from its rightmost point clockwise (y down).
    static func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double) -> String {
        let k = 0.5523
        let (ox, oy) = (rx * k, ry * k)
        let numbers: [[Double]] = [
            [cx + rx, cy],
            [cx + rx, cy + oy, cx + ox, cy + ry, cx, cy + ry],
            [cx - ox, cy + ry, cx - rx, cy + oy, cx - rx, cy],
            [cx - rx, cy - oy, cx - ox, cy - ry, cx, cy - ry],
            [cx + ox, cy - ry, cx + rx, cy - oy, cx + rx, cy],
        ]
        let text = numbers.map { $0.map(number).joined(separator: " ") }
        return "M\(text[0]) C\(text[1]) C\(text[2]) C\(text[3]) C\(text[4]) Z"
    }

    /// `value` as short as it reads back: no trailing `.0`, at most 4 decimals.
    static func number(_ value: Double) -> String {
        let rounded = (value * 10_000).rounded() / 10_000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }

    // MARK: Pictures

    /// A `size`-pixel square PNG of `pose` on transparency.
    static func png(_ pose: Pose, size: Int) -> Data {
        picture(size: size) { context in
            context.scaleBy(x: Double(size) / 100, y: Double(size) / 100)
            draw(layers(pose), in: context)
        }
    }

    /// The app icon: the idle goose on a teal gradient, an opaque square (iOS rounds the corners).
    static func iconPNG(size: Int) -> Data {
        picture(size: size) { context in
            context.scaleBy(x: Double(size) / 100, y: Double(size) / 100)
            let colors = [color(0x2BC3B9, alpha: 1), color(0x0F8584, alpha: 1)] as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 100), options: [.drawsAfterEndLocation])
            }
            context.setFillColor(color(0x0B6B6A, alpha: 0.5))
            context.fillEllipse(in: CGRect(x: 16, y: 85, width: 68, height: 10))
            context.translateBy(x: 6, y: 3)
            context.scaleBy(x: 0.88, y: 0.88)
            draw(layers(.idle), in: context)
        }
    }

    /// Draws into a `size` square with y down, the grid's own orientation.
    private static func picture(size: Int, _ draw: (CGContext) -> Void) -> Data {
        guard let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        context.translateBy(x: 0, y: Double(size))
        context.scaleBy(x: 1, y: -1)
        draw(context)
        guard let image = context.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return data as Data
    }

    private static func draw(_ layers: [Layer], in context: CGContext) {
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for layer in layers {
            let path = cgPath(layer.shape)
            if let fill = layer.fill {
                context.addPath(path)
                context.setFillColor(color(fill.rgb, alpha: layer.opacity))
                context.fillPath()
            }
            if let stroke = layer.stroke {
                context.addPath(path)
                context.setStrokeColor(color(stroke.rgb, alpha: layer.opacity))
                context.setLineWidth(layer.width)
                context.strokePath()
            }
        }
    }

    private static func cgPath(_ shape: GooseShape) -> CGPath {
        let path = CGMutablePath()
        var index = 0
        func point() -> CGPoint {
            defer { index += 2 }
            return CGPoint(x: shape.points[index], y: shape.points[index + 1])
        }
        for op in shape.ops {
            switch op {
            case "M": path.move(to: point())
            case "L": path.addLine(to: point())
            case "C":
                let (first, second, end) = (point(), point(), point())
                path.addCurve(to: end, control1: first, control2: second)
            default: path.closeSubpath()
            }
        }
        return path
    }

    private static func color(_ rgb: UInt32, alpha: Double) -> CGColor {
        CGColor(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255, alpha: alpha)
    }

    // MARK: The app's Goose.swift

    /// `Goose.swift` of the Goose Alarm app: `GoosePose`, its layers as data and `GooseView` drawing them.
    static func swiftSource() -> String {
        var lines = [
            "import SwiftUI",
            "",
            "// The goose, on a 100-point grid (y down): each pose a list of layers, each layer path commands (M move, L line,",
            "// C curve, Z close) and their points. Drawn from the mascot's SVG; change the art there, not here.",
            "",
            "enum GoosePose {",
        ]
        lines += Pose.allCases.map { "    case \($0.rawValue)" }
        lines += [
            "",
            "    var layers: [GooseLayer] {",
            "        switch self {",
        ]
        lines += Pose.allCases.map { "        case .\($0.rawValue): GooseArtwork.\($0.rawValue)" }
        lines += ["        }", "    }", "}", "", "extension Color {"]
        lines += Ink.allCases.map { ink in
            let (red, green, blue) = ink.components
            return "    static let goose\(ink.rawValue.prefix(1).uppercased() + ink.rawValue.dropFirst()) = "
                + "Color(red: \(number(red)), green: \(number(green)), blue: \(number(blue)))"
        }
        lines += ["}", "", "enum GooseArtwork {"]
        for pose in Pose.allCases {
            lines.append("    static let \(pose.rawValue): [GooseLayer] = [")
            lines += layers(pose).map { "        \(literal($0))," }
            lines.append("    ]")
        }
        lines += ["}", ""]
        return lines.joined(separator: "\n") + viewSource
    }

    private static func literal(_ layer: Layer) -> String {
        let colorName = { (ink: Ink?) in ink.map { ".goose\($0.rawValue.prefix(1).uppercased() + $0.rawValue.dropFirst())" } ?? "nil" }
        return "GooseLayer(\"\(layer.shape.ops)\", [\(layer.shape.points.map(number).joined(separator: ", "))], "
            + "fill: \(colorName(layer.fill)), stroke: \(colorName(layer.stroke)), width: \(number(layer.width)), "
            + "opacity: \(number(layer.opacity)))"
    }

    private static let viewSource = """
    struct GooseLayer {
        let ops: String
        let points: [Double]
        let fill: Color?
        let stroke: Color?
        let width: Double
        let opacity: Double

        init(_ ops: String, _ points: [Double], fill: Color?, stroke: Color?, width: Double, opacity: Double) {
            self.ops = ops
            self.points = points
            self.fill = fill
            self.stroke = stroke
            self.width = width
            self.opacity = opacity
        }

        func path(scale: Double) -> Path {
            var path = Path()
            var index = 0
            func point() -> CGPoint {
                defer { index += 2 }
                return CGPoint(x: points[index] * scale, y: points[index + 1] * scale)
            }
            for op in ops {
                switch op {
                case "M": path.move(to: point())
                case "L": path.addLine(to: point())
                case "C":
                    let (first, second, end) = (point(), point(), point())
                    path.addCurve(to: end, control1: first, control2: second)
                default: path.closeSubpath()
                }
            }
            return path
        }
    }

    /// The goose in `pose`, as big as fits, square.
    struct GooseView: View {
        var pose = GoosePose.idle

        var body: some View {
            Canvas { context, size in
                let scale = min(size.width, size.height) / 100
                for layer in pose.layers {
                    let path = layer.path(scale: scale)
                    if let fill = layer.fill { context.fill(path, with: .color(fill.opacity(layer.opacity))) }
                    if let stroke = layer.stroke {
                        context.stroke(path, with: .color(stroke.opacity(layer.opacity)),
                                       style: StrokeStyle(lineWidth: layer.width * scale, lineCap: .round, lineJoin: .round))
                    }
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .accessibilityHidden(true)
        }
    }

    """
}
