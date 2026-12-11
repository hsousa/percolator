import Foundation

/// The parts of a DeviceKit chrome bundle's `chrome.json` (`<id>.devicechrome/Contents/Resources/chrome.json`) a 2D
/// frame needs (#351). Only `images.sizing` and the body art (`images.composite`, else all eight slices) are required; a
/// malformed input entry is dropped.
struct ChromeManifest: Decodable, Sendable {
    struct Sizing: Decodable, Sendable {
        let leftWidth: Double
        let rightWidth: Double
        let topHeight: Double
        let bottomHeight: Double
    }

    struct Edges: Decodable, Sendable {
        var top: Double = 0
        var left: Double = 0
        var bottom: Double = 0
        var right: Double = 0

        init() {}

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            top = try container.decodeIfPresent(Double.self, forKey: .top) ?? 0
            left = try container.decodeIfPresent(Double.self, forKey: .left) ?? 0
            bottom = try container.decodeIfPresent(Double.self, forKey: .bottom) ?? 0
            right = try container.decodeIfPresent(Double.self, forKey: .right) ?? 0
        }

        private enum CodingKeys: String, CodingKey { case top, left, bottom, right }
    }

    struct Images: Decodable, Sendable {
        /// PDF name without extension (`PhoneComposite`): the whole body, drawn for one fixed screen size.
        let composite: String?
        /// Without a composite (`phone`: iPhone SE; the iPads; watches) the body is eight PDFs: corners and edges.
        let topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left: String?

        /// The eight slice names, clockwise from the top left; nil unless all are listed.
        var slices: [String]? {
            let names = [topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left].compactMap(\.self)
            return names.count == 8 ? names : nil
        }
        /// Bezel thickness: the body's edge to the screen's edge.
        let sizing: Sizing
        /// Room around the body for buttons sticking out.
        let devicePadding: Edges?
    }

    struct Border: Decodable, Sendable { let cornerRadiusX: Double? }
    struct Paths: Decodable, Sendable { let simpleOutsideBorder: Border? }

    struct Offset: Decodable, Sendable { let x: Double; let y: Double }
    struct Offsets: Decodable, Sendable { let normal: Offset }

    /// A hardware button: `image` PDF placed against the body's `anchor` edge (left|right|top|bottom), along it by
    /// `align` (leading|trailing|center), at `offsets.normal`.
    struct Input: Decodable, Sendable {
        let name: String
        let image: String
        let anchor: String
        let align: String?
        let offsets: Offsets
        let onTop: Bool?
    }

    let images: Images
    let paths: Paths?
    let inputs: [Input]

    /// The outer body corner radius, points (0 when absent).
    var bodyCornerRadius: Double { paths?.simpleOutsideBorder?.cornerRadiusX ?? 0 }

    private enum CodingKeys: String, CodingKey { case images, paths, inputs }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        images = try container.decode(Images.self, forKey: .images)
        paths = try? container.decodeIfPresent(Paths.self, forKey: .paths)
        inputs = ((try? container.decodeIfPresent([Lossy<Input>].self, forKey: .inputs)) ?? nil)?.compactMap(\.value) ?? []
    }

    /// `data` decoded; nil when it isn't a manifest or a size is negative or not finite.
    static func decode(_ data: Data) -> ChromeManifest? {
        guard let manifest = try? JSONDecoder().decode(ChromeManifest.self, from: data) else { return nil }
        let sizing = manifest.images.sizing
        let padding = manifest.images.devicePadding ?? Edges()
        let values = [sizing.leftWidth, sizing.rightWidth, sizing.topHeight, sizing.bottomHeight,
                      padding.top, padding.left, padding.bottom, padding.right, manifest.bodyCornerRadius]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 && $0 < 10_000 }) else { return nil }
        return manifest
    }

    private struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
    }
}
