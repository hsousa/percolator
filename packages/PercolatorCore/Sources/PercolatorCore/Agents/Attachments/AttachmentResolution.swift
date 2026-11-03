import Foundation
import PercolatorProtocol

/// Turns what a provider's rebuilt history says about attachments back into the agent's store entries, numbered as their
/// tokens were: placeholders (id from an image's hash or path, number from the token the text before it ends with) become
/// the index's entries, unknown ids go; a `[File #n: <path in this store>]` (or `[Image #n: …]`) becomes `[File #n]` (`[Image #n]`) plus that entry as #n.
/// Order: first appearance of each number's token in the text; placeholders without a number go last and take their
/// 1-based position (the next unused number from there, so numbers stay unique).
enum AttachmentResolution {
    static let unnumbered = 0
    /// `[File #n: path]`, or `[Image #n: path]` (an image its provider couldn't prepare, named by path like a file).
    static var pathToken: Regex<(Substring, Substring, Substring, Substring)> { /\[(File|Image) #(\d+): ([^\]\n]+)\]/ }
    static var anyToken: Regex<(Substring, Substring)> { /\[(?:Image|File) #(\d+)\]/ }
    /// A token ending the text: its word and number (`trailingTokenNumber`, `PromptSegments.namingUnsent`).
    static var trailingToken: Regex<(Substring, Substring, Substring)> { /\[(Image|File) #(\d+)\]$/ }

    /// A placeholder whose id is the hash of the image's bytes (Claude's transcript); the only kind the sent-hash aliases
    /// (`AttachmentResolver.aliases`) may map to a stored id.
    static func placeholder(_ id: AttachmentID, number: Int?) -> PromptAttachment {
        PromptAttachment(number: number ?? unnumbered, id: id, info: nil)
    }

    /// A placeholder for an image a provider's history names by `path` (Codex): only exactly `<directory>/<sha>/<one
    /// component>` (the same text containment as `[File #n: path]`: no empty, `.` or `..` component), whose component is
    /// `ImageNormalizer.convertedName` or doesn't start with a dot, and which exists there as a regular file (`lstat`, so no
    /// symlink), becomes one; anything else is nil (omitted). A path into a directory that isn't an entry's (a sent-bytes
    /// alias hash, say) never yields one, so no alias lookup can be reached through a path; `info` is nil like a hash one.
    static func pathPlaceholder(_ path: String, directory: URL?, number: Int?) -> PromptAttachment? {
        guard let directory, let rest = storeRest(path, directory: directory), rest.count == 2,
              let id = AttachmentID(rawValue: String(rest[0])), rest[1] == ImageNormalizer.convertedName || !rest[1].hasPrefix("."),
              isRegularFile(path) else { return nil }
        return PromptAttachment(number: number ?? unnumbered, id: id, info: nil)
    }

    private static func isRegularFile(_ path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0 && (status.st_mode & S_IFMT) == S_IFREG
    }

    static func trailingTokenNumber(_ text: String) -> Int? {
        text.firstMatch(of: trailingToken).flatMap { Int($0.output.2) }
    }

    static func resolve(_ event: AgentEvent, index: [AttachmentID: AttachmentInfo], directory: URL?) -> AgentEvent {
        guard case .userMessage(var message) = event else { return event }
        var found: [PromptAttachment] = (message.attachments ?? []).compactMap { placeholder in
            guard let info = index[placeholder.id] else { return nil }
            return PromptAttachment(number: placeholder.number, id: info.id, info: info)
        }
        if let directory {
            message.text = message.text.replacing(pathToken) { match in
                guard let file = storeFile(match.output.2, path: String(match.output.3), index: index, directory: directory) else {
                    return String(match.output.0)
                }
                found.append(file)
                return "[\(match.output.1) #\(file.number)]"
            }
        }
        message.attachments = ordered(found, text: message.text)
        return .userMessage(message)
    }

    /// A `[File #n: path]` / `[Image #n: path]` whose path is exactly `<directory>/<sha>/<name>` of a known entry (`<name>`
    /// not dot-prefixed unless it is `ImageNormalizer.convertedName`, the converted sibling); anything else stays text.
    private static func storeFile(_ number: Substring, path: String, index: [AttachmentID: AttachmentInfo], directory: URL) -> PromptAttachment? {
        guard let number = Int(number), let rest = storeRest(path, directory: directory), rest.count == 2,
              rest[1] == ImageNormalizer.convertedName || !rest[1].hasPrefix("."),
              let id = AttachmentID(rawValue: String(rest[0])), let info = index[id] else { return nil }
        return PromptAttachment(number: number, id: id, info: info)
    }

    /// The components of `path` below `directory`, compared as text (`standardizedFileURL` would turn `/private/tmp` into
    /// `/tmp`): the directory's own text plus components none of which is empty, `.` or `..`; nil otherwise.
    static func storeRest(_ path: String, directory: URL) -> [Substring]? {
        let root = directory.path.hasSuffix("/") ? directory.path : directory.path + "/"
        guard path.hasPrefix(root) else { return nil }
        let rest = path.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false)
        return rest.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) ? nil : rest
    }

    private static func ordered(_ found: [PromptAttachment], text: String) -> [PromptAttachment]? {
        var numbered: [PromptAttachment] = []
        var seen = Set<Int>()
        for match in text.matches(of: anyToken) {
            guard let number = Int(match.output.1), seen.insert(number).inserted,
                  let attachment = found.first(where: { $0.number == number }) else { continue }
            numbered.append(attachment)
        }
        // Numbered but whose token isn't in the text (edited history): kept after, in list order.
        for attachment in found where attachment.number != unnumbered && !seen.contains(attachment.number) {
            seen.insert(attachment.number)
            numbered.append(attachment)
        }
        var result = numbered
        for attachment in found where attachment.number == unnumbered {
            var number = result.count + 1
            while seen.contains(number) { number += 1 }
            seen.insert(number)
            result.append(PromptAttachment(number: number, id: attachment.id, info: attachment.info))
        }
        return result.isEmpty ? nil : result
    }
}

/// An agent's store as rebuilt and mirrored user messages see it (`AttachmentResolution.resolve` with it).
struct AttachmentResolver: Sendable {
    let index: [AttachmentID: AttachmentInfo]
    let directory: URL
    /// Hash of the bytes a provider sent → stored id (a transcript's image is what was sent, not the upload).
    var aliases: [AttachmentID: AttachmentID] = [:]

    func resolve(_ event: AgentEvent) -> AgentEvent {
        guard !aliases.isEmpty, case .userMessage(var message) = event else {
            return AttachmentResolution.resolve(event, index: index, directory: directory)
        }
        message.attachments = message.attachments?.map { attachment in
            index[attachment.id] == nil ? aliases[attachment.id].map { AttachmentResolution.placeholder($0, number: attachment.number) } ?? attachment : attachment
        }
        return AttachmentResolution.resolve(.userMessage(message), index: index, directory: directory)
    }

    /// A rebuilt history with each user message's attachments resolved.
    func resolve(_ history: RebuiltHistory) -> RebuiltHistory {
        var history = history
        for index in history.records.indices {
            history.records[index].events = history.records[index].events.map(resolve)
        }
        return history
    }
}
