import Foundation
import PercolatorProtocol

extension SettingsModel {
    /// The daemon's image size cap (`ConfigLoader.maxIconImageBytes`); checked here for an early error.
    public static let maxIconImageBytes = 1_048_576
    /// Extensions the daemon accepts (`ConfigLoader.iconImageExtensions`).
    public static let iconImageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "pdf", "svg"]

    public enum IconImportError: Error, Equatable, Sendable {
        case tooLarge
        case unsupportedType
    }
}

/// What the icon picker's Image tab asks of a daemon (`DaemonStore`; tests fake it).
@MainActor
public protocol IconPickerStore: AnyObject {
    func projectIconCandidates(_ id: ProjectID) async throws -> [IconCandidate]
    func importProjectIcon(_ id: ProjectID, sourcePath: String) async throws -> String
    func setIcon(_ icon: ProjectIcon, project: ProjectID, scope: SettingScopeAction) async throws
}

extension DaemonStore: IconPickerStore {}

extension DaemonStore {
    /// The daemon keeps emoji icons and any space colour (#1583); an older one refuses the icon and reads the colour as gray.
    public var supportsEmojiIcons: Bool { (peerProtocol ?? 0) >= ProtocolVersion.emojiIcons }

    /// A project's colour, for the person only (`SettingWrite.pick`): nil (Default), or the colour Shared already holds, removes
    /// their own.
    public func setTint(_ hex: String?, project: Project) async throws {
        let settings = projects.first { $0.id == project.id }?.settings ?? project.settings
        _ = try await updateProjectSetting(project.id, SettingWrite.pick(hex.map { .string($0) }, key: .tint, in: settings))
    }

    /// Clears the project's tint and icon in every layer that sets them, or with `ownOnly` the person's own values, never the
    /// repo's shared ones; what is unset is left alone.
    public func resetAppearance(of project: ProjectID, ownOnly: Bool = false) async throws {
        for key in [ProjectSettingKey.tint, .icon] {
            let settings = projects.first { $0.id == project }?.settings
            let own = settings?[key].user == nil ? nil : SettingWrite(key: key, user: .remove)
            guard let write = ownOnly ? own : SettingScope(settings: settings, key: key).write(for: .resetToDefault) else { continue }
            _ = try await updateProjectSetting(project, write)
        }
    }

    /// `project.iconImage`: the bytes of the project's resolved icon image, or with `path` (a candidate's repo-relative
    /// path; an Icon Composer bundle answers its rendered PNG) that file's. `pixels` asks for a daemon-rendered PNG
    /// thumbnail (clamped to 64/128/256; the original when the daemon can't do better); nil = the original bytes. Plain
    /// request; throws `ProtocolError`.
    public func projectIconImage(_ id: ProjectID, path: String? = nil, pixels: Int? = nil) async throws -> ProjectIconImage {
        let params = ProjectIconImageParams(projectID: id, path: path, pixels: pixels)
        guard case .projectIconImage(let image) = try await send(.projectIconImage(params)) else {
            throw ClientError.unexpectedResponse
        }
        return image
    }

    /// `project.iconCandidates`: images in the project that could be its icon, ranked (on demand; plain request).
    public func projectIconCandidates(_ id: ProjectID) async throws -> [IconCandidate] {
        guard case .projectIconCandidates(let result) = try await send(.projectIconCandidates(ProjectIconCandidatesParams(projectID: id))) else {
            throw ClientError.unexpectedResponse
        }
        return result.candidates
    }

    /// `project.importIcon` with `sourcePath`: the daemon renders the repo's Icon Composer bundle to PNG and stores it as
    /// an imported image; returns the stored repo-relative path (settings unchanged).
    public func importProjectIcon(_ id: ProjectID, sourcePath: String) async throws -> String {
        let params = ImportProjectIconParams(projectID: id, data: Data(), ext: "png", sourcePath: sourcePath)
        guard case .projectIconImported(let result) = try await send(.projectImportIcon(params)) else {
            throw ClientError.unexpectedResponse
        }
        return result.path
    }

    /// `project.importIcon`: stores the image in the repo (`.percolator/icon.<ext>`); returns its repo-relative path.
    public func importProjectIcon(_ id: ProjectID, data: Data, ext: String) async throws -> String {
        guard case .projectIconImported(let result) = try await send(.projectImportIcon(ImportProjectIconParams(projectID: id, data: data, ext: ext))) else {
            throw ClientError.unexpectedResponse
        }
        return result.path
    }

    /// Sets `appearance.icon` in `scope` (`.useShared` writes Shared and clears User, as the scope menu's move does; any
    /// other action writes User).
    public func setIcon(_ icon: ProjectIcon, project: ProjectID, scope: SettingScopeAction) async throws {
        let value = ProjectSettingValue.icon(icon)
        let write = scope == .useShared
            ? SettingWrite(key: .icon, user: .remove, shared: .set(value))
            : SettingWrite(key: .icon, user: .set(value))
        try await updateProjectSetting(project, write)
    }

    /// Imports the file at `fileURL` into the repo and points `appearance.icon` at it. Type and size are checked first
    /// (`SettingsModel.IconImportError`, no request sent). If the import succeeds and the setting update fails, the error
    /// surfaces and the imported file stays in the repo (the daemon overwrites it on the next import).
    public func importIconImage(fileURL: URL, project: ProjectID, scope: SettingScopeAction) async throws {
        let (ext, data) = try await Self.readIconFile(fileURL)
        let path = try await importProjectIcon(project, data: data, ext: ext)
        try await setIcon(.image(path), project: project, scope: scope)
    }

    /// The checked extension (lowercased) and bytes of an icon file; the stat and the read run off the main actor (#651).
    @concurrent nonisolated static func readIconFile(_ fileURL: URL) async throws -> (ext: String, data: Data) {
        let ext = fileURL.pathExtension.lowercased()
        guard SettingsModel.iconImageExtensions.contains(ext) else { throw SettingsModel.IconImportError.unsupportedType }
        if let size = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > SettingsModel.maxIconImageBytes {
            throw SettingsModel.IconImportError.tooLarge
        }
        let data = try Data(contentsOf: fileURL)
        guard data.count <= SettingsModel.maxIconImageBytes else { throw SettingsModel.IconImportError.tooLarge }
        return (ext, data)
    }
}
