import CoreGraphics
import Foundation
import PercolatorProtocol

/// Where the simulator picture and its device frame go inside the surface (#351). Pure and AppKit-free (iOS reuses
/// it). All rects are in `available`'s coordinates (top-left origin), already turned by the device orientation.
///
/// Two ways to draw the frame, never both: `usesImage` draws the daemon's frame PNG over the picture (its screen
/// opening is transparent at `screen`; the PNG already contains the bezel and the side buttons); otherwise the UI draws
/// a plain rounded bezel (`body`) around `screen`.
public struct SimulatorFrameLayout: Equatable, Sendable {
    /// The frame body including the bezel, as drawn (the image's bounds turned by `imageRotation`, or the fallback bezel).
    public var body: CGRect
    /// Where the picture goes. Its aspect is the picture's (`pixelSize` turned by the orientation).
    public var screen: CGRect
    public var screenCornerRadius: CGFloat
    public var bodyCornerRadius: CGFloat
    /// true: draw the frame PNG (`activeFrameID`) over the picture; false: draw the fallback bezel (or none, see `body`).
    public var usesImage: Bool
    public var activeFrameID: String?
    /// Clockwise degrees (0/90/180/270) the PNG must be drawn turned by to fill `body`.
    public var imageRotation: Int
    /// `screen`'s corners when they differ, turned like the rects; nil = all `screenCornerRadius`.
    public var unevenScreenCorners: SimulatorCornerRadii?
    /// The frame image's pressable buttons (#1371), placed and turned like `screen`; empty without a frame image.
    public var buttons: [Button] = []

    /// A pressable button drawn on the frame and where it is.
    public struct Button: Equatable, Sendable {
        public var button: SimulatorButton
        public var rect: CGRect
        public init(button: SimulatorButton, rect: CGRect) { self.button = button; self.rect = rect }
    }

    /// `screen`'s four corner radii.
    var screenCorners: SimulatorCornerRadii { unevenScreenCorners ?? .uniform(Double(screenCornerRadius)) }

    public static let zero = SimulatorFrameLayout(
        body: .zero, screen: .zero, screenCornerRadius: 0, bodyCornerRadius: 0, usesImage: false,
        activeFrameID: nil, imageRotation: 0)

    /// No frame: the picture fills `available` (`body == screen`, no corner radius: the picture is drawn unclipped, as
    /// before frames). Non-finite or negative sizes give an empty screen.
    public static func unframed(available: CGSize) -> SimulatorFrameLayout {
        let size = isUsable(available) ? available : .zero
        let rect = CGRect(origin: .zero, size: size)
        return SimulatorFrameLayout(body: rect, screen: rect, screenCornerRadius: 0, bodyCornerRadius: 0,
                                    usesImage: false, activeFrameID: nil, imageRotation: 0)
    }

    /// - Parameters:
    ///   - frames: the device's frames (nil/empty → fallback). A foldable shows the frame of its lit screen
    ///     (`litScreen`, the worker's report), or only while that is unknown `.cover` when closed (`hinge` nil/0/non-finite)
    ///     else `.inner`; a non-foldable `.main` (else the first). No matching frame → fallback.
    ///   - pixelSize: the picture's unrotated pixel size; 90/270 swap it, like `SimulatorInputMapping.contentRect`.
    ///   - showsFrame: false → `body == screen`, the corner radius kept so the picture stays rounded.
    /// Zero, negative or non-finite sizes give `.zero`.
    public static func make(
        frames: [SimulatorFrame]?, deviceName: String, foldable: Bool, hinge: Double?, litScreen: SimulatorFrameScreen? = nil,
        pixelSize: CGSize, orientationDegrees: Int, available: CGSize, showsFrame: Bool
    ) -> SimulatorFrameLayout {
        guard isUsable(available), isUsable(pixelSize) else { return .zero }
        let turns = SimulatorInputMapping.quarterTurns(orientationDegrees)
        let picture = turns.isMultiple(of: 2) ? pixelSize : CGSize(width: pixelSize.height, height: pixelSize.width)
        let frame = pick(frames, foldable: foldable, hinge: hinge, litScreen: litScreen)

        if showsFrame, let frame {
            return image(frame, turns: turns, picture: picture, available: available)
        }
        if !showsFrame {
            let screen = fit(picture, in: CGRect(origin: .zero, size: available))
            let radius: CGFloat
            var corners: SimulatorCornerRadii?
            if let frame {
                let opening = rotate(rect(frame.screenRect), turns: turns, width: frame.imageWidth, height: frame.imageHeight)
                radius = CGFloat(max(frame.screenCornerRadius, 0)) * screen.width / opening.width
                corners = unevenCorners(frame, turns: turns, scale: screen.width / opening.width)
            } else {
                radius = profile(for: deviceName).screenRadius * min(screen.width, screen.height)
            }
            return SimulatorFrameLayout(
                body: screen, screen: screen, screenCornerRadius: radius, bodyCornerRadius: radius,
                usesImage: false, activeFrameID: nil, imageRotation: 0, unevenScreenCorners: corners)
        }
        return fallback(profile(for: deviceName), picture: picture, available: available)
    }

    // MARK: Image

    private static func image(_ frame: SimulatorFrame, turns: Int, picture: CGSize, available: CGSize) -> SimulatorFrameLayout {
        let width = CGFloat(frame.imageWidth), height = CGFloat(frame.imageHeight)
        let turned = turns.isMultiple(of: 2) ? CGSize(width: width, height: height) : CGSize(width: height, height: width)
        let scale = min(available.width / turned.width, available.height / turned.height)
        let size = CGSize(width: turned.width * scale, height: turned.height * scale)
        let origin = CGPoint(x: (available.width - size.width) / 2, y: (available.height - size.height) / 2)
        func place(_ r: CGRect) -> CGRect {
            CGRect(x: origin.x + r.minX * scale, y: origin.y + r.minY * scale, width: r.width * scale, height: r.height * scale)
        }
        let opening = rotate(rect(frame.screenRect), turns: turns, width: width, height: height)
        let screen = fit(picture, in: place(opening))
        let source = rect(frame.screenRect)
        let bezel = max(0, min(source.minX, source.minY, width - source.maxX, height - source.maxY))
        let body = CGRect(origin: origin, size: size)
        let screenRadius = CGFloat(max(frame.screenCornerRadius, 0)) * scale
        let bodyRadius = min((CGFloat(max(frame.screenCornerRadius, 0)) + bezel) * scale, min(size.width, size.height) / 2)
        // One click target per button (the first listed): two would share an accessibility id.
        var buttons: [Button] = []
        for button in frame.buttons ?? [] where !buttons.contains(where: { $0.button == button.button }) {
            let values = [button.rect.x, button.rect.y, button.rect.width, button.rect.height]
            guard values.allSatisfy(\.isFinite), button.rect.width > 0, button.rect.height > 0 else { continue }
            buttons.append(Button(button: button.button, rect: place(rotate(rect(button.rect), turns: turns, width: width, height: height))))
        }
        return SimulatorFrameLayout(
            body: body, screen: screen, screenCornerRadius: screenRadius, bodyCornerRadius: bodyRadius,
            usesImage: true, activeFrameID: frame.id, imageRotation: turns * 90,
            unevenScreenCorners: unevenCorners(frame, turns: turns, scale: scale), buttons: buttons)
    }

    private static func unevenCorners(_ frame: SimulatorFrame, turns: Int, scale: CGFloat) -> SimulatorCornerRadii? {
        frame.screenCornerRadii?.map { $0.isFinite ? max($0, 0) * Double(scale) : 0 }.turned(turns)
    }

    // MARK: Fallback

    struct Profile: Equatable {
        /// Fractions of the screen's shorter side.
        var bezel: CGFloat
        var screenRadius: CGFloat
        var bodyRadius: CGFloat
    }

    static let phoneProfile = Profile(bezel: 0.055, screenRadius: 0.105, bodyRadius: 0.15)
    static let tabletProfile = Profile(bezel: 0.065, screenRadius: 0.045, bodyRadius: 0.105)

    static func profile(for deviceName: String) -> Profile {
        deviceName.range(of: "iPad", options: .caseInsensitive) != nil ? tabletProfile : phoneProfile
    }

    private static func fallback(_ profile: Profile, picture: CGSize, available: CGSize) -> SimulatorFrameLayout {
        let short = min(picture.width, picture.height)
        let bezel = profile.bezel * short
        let bodySize = CGSize(width: picture.width + 2 * bezel, height: picture.height + 2 * bezel)
        let scale = min(available.width / bodySize.width, available.height / bodySize.height)
        let size = CGSize(width: bodySize.width * scale, height: bodySize.height * scale)
        let body = CGRect(x: (available.width - size.width) / 2, y: (available.height - size.height) / 2,
                          width: size.width, height: size.height)
        let screen = CGRect(x: body.minX + bezel * scale, y: body.minY + bezel * scale,
                            width: picture.width * scale, height: picture.height * scale)
        return SimulatorFrameLayout(
            body: body, screen: screen, screenCornerRadius: profile.screenRadius * short * scale,
            bodyCornerRadius: profile.bodyRadius * short * scale, usesImage: false, activeFrameID: nil,
            imageRotation: 0)
    }

    // MARK: Helpers

    /// A foldable's frame follows the LIT screen (the worker lights the cover below ~20°, the inner above ~85°, the
    /// brighter one between), so `litScreen` decides; the hinge is only the stand-in while it is unknown.
    /// The id of the frame `make` would pick, independent of any size: stable across degenerate or changing sizes (#349).
    static func pickedFrameID(frames: [SimulatorFrame]?, foldable: Bool, hinge: Double?, litScreen: SimulatorFrameScreen?) -> String? {
        pick(frames, foldable: foldable, hinge: hinge, litScreen: litScreen)?.id
    }

    private static func pick(_ frames: [SimulatorFrame]?, foldable: Bool, hinge: Double?,
                             litScreen: SimulatorFrameScreen?) -> SimulatorFrame? {
        guard let frames, !frames.isEmpty else { return nil }
        let chosen: SimulatorFrame?
        if foldable {
            let closed = (hinge.flatMap { $0.isFinite ? $0 : nil } ?? 0) == 0
            let wanted: SimulatorFrameScreen = litScreen.flatMap { $0 == .main ? nil : $0 } ?? (closed ? .cover : .inner)
            chosen = frames.first { $0.screen == wanted }
        } else {
            chosen = frames.first { $0.screen == .main } ?? frames.first
        }
        guard let chosen, isValid(chosen) else { return nil }
        return chosen
    }

    private static func isValid(_ frame: SimulatorFrame) -> Bool {
        let values = [frame.imageWidth, frame.imageHeight, frame.screenRect.x, frame.screenRect.y,
                      frame.screenRect.width, frame.screenRect.height, frame.screenCornerRadius]
        return values.allSatisfy(\.isFinite) && frame.imageWidth > 0 && frame.imageHeight > 0
            && frame.screenRect.width > 0 && frame.screenRect.height > 0
    }

    private static func isUsable(_ size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private static func rect(_ r: SimulatorFrameRect) -> CGRect {
        CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
    }

    /// `r` (inside a `width`×`height` image) after turning the image `turns` quarter turns clockwise.
    private static func rotate(_ r: CGRect, turns: Int, width: Double, height: Double) -> CGRect {
        let w = CGFloat(width), h = CGFloat(height)
        switch turns {
        case 1: return CGRect(x: h - r.maxY, y: r.minX, width: r.height, height: r.width)
        case 2: return CGRect(x: w - r.maxX, y: h - r.maxY, width: r.width, height: r.height)
        case 3: return CGRect(x: r.minY, y: w - r.maxX, width: r.height, height: r.width)
        default: return r
        }
    }

    /// The largest rect of `size`'s aspect centred in `box` (`box` itself when the aspects already agree).
    private static func fit(_ size: CGSize, in box: CGRect) -> CGRect {
        guard box.width > 0, box.height > 0 else { return .zero }
        if abs(size.width / size.height - box.width / box.height) < 1e-6 { return box }
        let scale = min(box.width / size.width, box.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(x: box.midX - fitted.width / 2, y: box.midY - fitted.height / 2,
                      width: fitted.width, height: fitted.height)
    }
}
