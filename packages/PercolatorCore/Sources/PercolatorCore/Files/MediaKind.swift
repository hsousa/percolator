import Foundation

/// Audio and video files a preview tab plays (#1572): by extension and the container's leading bytes, like
/// `FileReader.ImageKind`. A container the player can't open (webm, mkv, ogg on some systems) is still media: the client says
/// so. `.ts` is TypeScript here, never an MPEG transport stream.
enum MediaKind: Equatable {
    case mp4, m4v, mov, m4a, mp3, aac, wav, aiff, caf, flac, webm, mkv, ogg

    /// Leading bytes `matches` looks at.
    static let magicBytes = 16

    init?(extension ext: String) {
        switch ext.lowercased() {
        case "mp4": self = .mp4
        case "m4v": self = .m4v
        case "mov", "qt": self = .mov
        case "m4a", "m4b": self = .m4a
        case "mp3": self = .mp3
        case "aac": self = .aac
        case "wav", "wave": self = .wav
        case "aif", "aiff", "aifc": self = .aiff
        case "caf": self = .caf
        case "flac": self = .flac
        case "webm": self = .webm
        case "mkv": self = .mkv
        case "ogg", "oga", "opus": self = .ogg
        default: return nil
        }
    }

    var mimeType: String {
        switch self {
        case .mp4: "video/mp4"
        case .m4v: "video/x-m4v"
        case .mov: "video/quicktime"
        case .m4a: "audio/mp4"
        case .mp3: "audio/mpeg"
        case .aac: "audio/aac"
        case .wav: "audio/wav"
        case .aiff: "audio/aiff"
        case .caf: "audio/x-caf"
        case .flac: "audio/flac"
        case .webm: "video/webm"
        case .mkv: "video/x-matroska"
        case .ogg: "audio/ogg"
        }
    }

    func matches(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(Self.magicBytes))
        func has(_ text: String, at offset: Int = 0) -> Bool {
            let wanted = Array(text.utf8)
            return bytes.count >= offset + wanted.count && Array(bytes[offset ..< offset + wanted.count]) == wanted
        }
        /// An MPEG audio frame's sync bits (`mask` over the second byte).
        func syncs(_ mask: UInt8, _ value: UInt8) -> Bool { bytes.count >= 2 && bytes[0] == 0xFF && bytes[1] & mask == value }
        switch self {
        case .mp4, .m4v, .m4a: return has("ftyp", at: 4)
        // QuickTime files older than `ftyp` start with any of its top-level atoms.
        case .mov: return ["ftyp", "moov", "mdat", "wide", "free", "skip"].contains { has($0, at: 4) }
        case .mp3: return has("ID3") || syncs(0xE0, 0xE0)
        case .aac: return has("ID3") || syncs(0xF6, 0xF0)
        case .wav: return (has("RIFF") || has("RF64")) && has("WAVE", at: 8)
        case .aiff: return has("FORM") && (has("AIFF", at: 8) || has("AIFC", at: 8))
        case .caf: return has("caff")
        case .flac: return has("fLaC")
        case .webm, .mkv: return bytes.starts(with: [0x1A, 0x45, 0xDF, 0xA3])
        case .ogg: return has("OggS")
        }
    }
}
