extension ImageNormalizer.Limits {
    /// Claude's per-image limits: base64 ≤ 5 MB (so ≤ 3 750 000 encoded bytes) and ≤ 8000 px on the long edge.
    static let claude = ImageNormalizer.Limits.claude(imageCount: 1)

    /// One turn's images share a 24 MB base64 budget (`totalBase64Budget`): each gets min(5 MB, budget / count) of base64.
    static let totalBase64Budget = 24_000_000

    static func claude(imageCount: Int) -> ImageNormalizer.Limits {
        let base64 = min(5_000_000, totalBase64Budget / max(1, imageCount))
        return ImageNormalizer.Limits(maxEncodedBytes: base64 / 4 * 3, maxLongEdge: 8000)
    }
}
