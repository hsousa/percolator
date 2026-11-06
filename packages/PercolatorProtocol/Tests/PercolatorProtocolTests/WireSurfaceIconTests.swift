import Foundation
import Testing
@testable import PercolatorProtocol

/// Field-level golden JSON of the project icon messages (#133), pinned from version 52: key names, `data` as base64,
/// and `ResolvedProjectIcon.image` inside a response envelope. Split from `WireSurfaceTests.swift` (length limits).
extension WireSurfaceTests {
    static let iconGoldenSurfaces: [Int: [String: String]] = [
        52: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        53: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        54: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        55: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        56: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        57: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        58: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        59: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        60: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        61: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        62: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        63: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        64: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        65: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
        66: [
            "ProjectIconImage": #"{"data":"AQID","token":"t","type":"png"}"#,
            "ImportProjectIconParams": #"{"data":"AQID","ext":"png","projectID":"h:p"}"#,
            "ImportProjectIconResult": #"{"path":".percolator\/icon.png"}"#,
            "ProjectSettings": #"{"entries":{},"localFileTracked":false,"resolvedIcon":{"image":"a.png","token":"t"},"sharedAvailable":true}"#,
            "ResponseEnvelope": #"{"id":1,"ok":true,"result":{"kind":"projectIconImage","value":{"data":"AQID","token":"t","type":"png"}},"type":"res"}"#,
            "ResolvedIconInEnvelope": #"{"image":"a.png","token":"t"}"#,
            "IconCandidate": #"{"kind":"iconComposer","path":"a\/Icon.icon","token":"t"}"#,
            "ProjectIconCandidatesParams": #"{"projectID":"h:p"}"#,
            "ProjectIconCandidates": #"{"candidates":[{"kind":"file","path":"logo.png","token":"t"}]}"#,
            "ProjectIconImageParamsPath": #"{"path":"a\/b.png","projectID":"h:p"}"#,
            "ProjectIconImageParamsPixels": #"{"path":"a\/b.png","pixels":128,"projectID":"h:p"}"#,
            "ImportProjectIconParamsSource": #"{"data":"","ext":"png","projectID":"h:p","sourcePath":"a\/Icon.icon"}"#,
        ],
    ]

    @Test func currentVersionMatchesItsPinnedIconGoldens() throws {
        func json(_ value: some Encodable) throws -> String {
            let encoder = PercolatorJSON.encoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(value), as: UTF8.self)
        }
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let image = ProjectIconImage(data: Data([1, 2, 3]), type: "png", token: "t")
        let settings = ProjectSettings(sharedAvailable: true, resolvedIcon: .image(path: "a.png", token: "t"))
        var withIcon = Self.project
        withIcon.settings = settings
        // The resolved icon as it travels: `res` → `project` result → `settings.resolvedIcon`.
        let envelope = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(Envelope.response(id: 1, .project(withIcon))))
        let resolved = (((envelope as? [String: Any])?["result"] as? [String: Any])?["value"] as? [String: Any])
            .flatMap { ($0["settings"] as? [String: Any])?["resolvedIcon"] }
        let resolvedText = try resolved.map {
            String(decoding: try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]), as: UTF8.self)
        }
        let current = try [
            "ProjectIconImage": json(image),
            "ImportProjectIconParams": json(ImportProjectIconParams(projectID: project, data: Data([1, 2, 3]), ext: "png")),
            "ImportProjectIconResult": json(ImportProjectIconResult(path: ".percolator/icon.png")),
            "ProjectSettings": json(settings),
            "ResponseEnvelope": json(Envelope.response(id: 1, .projectIconImage(image))),
            "ResolvedIconInEnvelope": resolvedText ?? "",
            "IconCandidate": json(IconCandidate(path: "a/Icon.icon", kind: .iconComposer, token: "t")),
            "ProjectIconCandidatesParams": json(ProjectIconCandidatesParams(projectID: project)),
            "ProjectIconCandidates": json(ProjectIconCandidates(candidates: [IconCandidate(path: "logo.png", kind: .file, token: "t")])),
            "ProjectIconImageParamsPath": json(ProjectIconImageParams(projectID: project, path: "a/b.png")),
            "ProjectIconImageParamsPixels": json(ProjectIconImageParams(projectID: project, path: "a/b.png", pixels: 128)),
            "ImportProjectIconParamsSource": json(ImportProjectIconParams(projectID: project, data: Data(), ext: "png", sourcePath: "a/Icon.icon")),
        ]
        let pinned = Self.iconGoldenSurfaces[ProtocolVersion.current] ?? [:]
        #expect(pinned.keys.sorted() == current.keys.sorted())
        for (name, text) in current.sorted(by: { $0.key < $1.key }) {
            #expect(pinned[name] == text, "\(name)")
        }
    }
}
