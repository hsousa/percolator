import Foundation
import PercolatorProtocol

/// Remote pictures in a panel's Markdown details (#1663, ADR 0071). The person allows a host per panel; only then is an
/// address fetched, by the daemon (`PanelImageFetcher`). A panel that declares `images` is asked how first (`image` event).
extension PanelService {
    static let imageEvent = "image"

    /// `panel.image`: the picture at `params.url` for the tab's panel. The host's permission is checked before the cache.
    func image(_ params: PanelImageParams) async throws -> PanelImage {
        let tab = try await store.panelTab(params.tabID, in: params.sessionID)
        guard let shown = imagePanel(of: params.tabID, drawing: params.url) else {
            throw ProtocolError(code: .panelActionGone, message: "The panel doesn't show that image")
        }
        guard params.url.utf8.count <= PanelImageParams.maxURLBytes, let url = URL(string: params.url), let host = PanelImageAddress.host(of: url) else {
            return PanelImageProblem.refused(PanelImageFetcher.addressMessage).image
        }
        guard images.hosts.allows(host, for: shown) else { return PanelImage(state: .notAllowed) }
        let key = PanelImageCache.Key(panel: shown, url: params.url)
        if let data = images.cache.data(for: key) { return PanelImage(state: .loaded, data: data) }
        // One fetch for everyone who asks meanwhile; it outlives an asker that leaves, and ends with the service (`outsideTabs`).
        let load = images.loads[key] ?? Task { await self.load(url, tab: tab, in: params.sessionID, while: { [hosts = images.hosts] in hosts.allows(host, for: shown) }) }
        images.loads[key] = load
        let image = await load.value
        if images.loads[key] == load { images.loads[key] = nil }
        // Taken back while it loaded.
        guard images.hosts.allows(host, for: shown) else { return PanelImage(state: .notAllowed) }
        if let data = image.data, !stopped { images.cache.store(data, for: key) }
        return image
    }

    /// `isAllowed` is asked again after each wait: a host taken back meanwhile is never sent anything.
    private func load(
        _ url: URL, tab: PanelTab, in sessionID: SessionID, while isAllowed: @escaping @Sendable () -> Bool
    ) async -> PanelImage {
        do {
            try await images.slots.acquire()
        } catch {
            return PanelImageProblem.failed("It couldn't be loaded").image
        }
        defer { images.slots.release() }
        guard isAllowed() else { return PanelImage(state: .notAllowed) }
        do {
            let (session, project, checkout) = try await place(sessionID)
            let fetcher = images.fetcher
            guard case .run(let definition, let manifest) = try await ready(tab.panel, project: project, checkout: checkout) else {
                return PanelImageProblem.failed("The panel can't run now").image
            }
            let ask: @Sendable () async throws -> PanelImageAnswer
            if manifest.images {
                let context = await context(manifest: manifest, session: session, project: project, checkout: checkout)
                let saved = savedProps(for: definition.name, in: PanelScope(definition, in: project.id), of: project)
                let runner = runner
                ask = {
                    try await runner.image(
                        definition, manifest: manifest, event: Self.imageEvent(for: url.absoluteString), state: tab.state,
                        props: manifest.props(saved: saved, own: tab.props), context: context).answer
                }
            } else {
                ask = { PanelImageAnswer() }
            }
            let result = try await outsideTabs {
                let answer = try await ask()
                guard isAllowed() else { throw CancellationError() }
                return try await fetcher.fetch(answer.url.flatMap { URL(string: $0) } ?? url, headers: answer.headers)
            }
            switch result {
            case .success(let data): return PanelImage(state: .loaded, data: data)
            case .failure(let problem as PanelImageProblem): return problem.image
            case .failure(let failure as PanelRunFailure): return PanelImageProblem.failed(failure.message).image
            case .failure: return PanelImageProblem.failed("It couldn't be loaded").image
            }
        } catch {
            return PanelImageProblem.failed((error as? ProtocolError)?.message ?? "It couldn't be loaded").image
        }
    }

    private static func imageEvent(for url: String) -> JSONValue { .object(["kind": .string(imageEvent), "url": .string(url)]) }

    /// `panel.setImageHost`: the panel's tabs show the change at once, and a host taken back loses its pictures and its loads.
    func setImageHost(_ params: PanelImageHostParams) async throws {
        guard PanelImageAddress.isValid(host: params.host) else { throw ProtocolError(code: .invalidRequest, message: "That isn't a host name") }
        let key: PanelImageKey
        switch (params.sessionID, params.tabID, params.panel) {
        case (let sessionID?, let tabID?, nil) where params.projectID == nil:
            _ = try await store.panelTab(tabID, in: sessionID)
            guard let shown = imagePanel(of: tabID) else {
                throw ProtocolError(code: .panelActionGone, message: "The panel isn't running")
            }
            key = shown
        case (nil, nil, let panel?):
            try PanelTabs.validate(name: panel)
            if let project = params.projectID, await store.project(project) == nil {
                throw ProtocolError(code: .notFound, message: "No such project \(project)")
            }
            key = PanelImageKey(scope: params.projectID.map { .project($0) } ?? .host, panel: panel)
        default:
            throw ProtocolError(code: .invalidRequest, message: "Name the panel of one tab, or one panel of a scope")
        }
        let hosts = images.hosts
        do {
            try await BlockingIO.run { try hosts.set(params.host, allowed: params.allowed, for: key) }
        } catch let error as ProtocolError {
            throw error
        } catch {
            throw ProtocolError(code: .internalError, message: "Couldn't save the host: \(error.localizedDescription)")
        }
        if !params.allowed {
            let isGone: (PanelImageCache.Key) -> Bool = { image in
                image.panel == key && URL(string: image.url).flatMap(PanelImageAddress.host(of:)) == params.host
            }
            images.cache.remove(where: isGone)
            for image in images.loads.keys.filter(isGone) { images.loads.removeValue(forKey: image)?.cancel() }
        }
        await publishImageHosts(of: key)
    }

    /// A check's `image` event: the panel's answer validated, never fetched. What it answered stays here: it may hold a login.
    func checkImage(
        _ params: PanelCheckParams, event: JSONValue, definition: PanelDefinition, manifest: PanelManifest, project: Project, context: PanelContext
    ) async throws -> PanelCheckResult {
        guard manifest.images else {
            throw ProtocolError(code: .invalidRequest, message: "\(definition.name) doesn't declare images in panel.json")
        }
        guard event["url"]?.stringValue != nil else { throw ProtocolError(code: .invalidRequest, message: "An image event needs a url") }
        let props = manifest.props(saved: savedProps(for: definition.name, in: PanelScope(definition, in: project.id), of: project), own: params.props)
        let runner = runner
        let started = Self.instant(clock)
        let result = try await outsideTabs { [state = params.state] in
            try await runner.image(definition, manifest: manifest, event: event, state: state, props: props, context: context).stderr
        }
        let milliseconds = Self.milliseconds(since: started, on: clock)
        switch result {
        case .success(let stderr): return PanelCheckResult(stderr: stderr, milliseconds: milliseconds)
        case .failure(let failure):
            let error = runError(of: failure)
            return PanelCheckResult(error: error, stderr: error.stderr, milliseconds: milliseconds)
        }
    }
}

/// `PanelService`'s pictures: who is allowed, what was fetched, what is being fetched.
struct PanelImages {
    static let maxLoads = 4

    let hosts: PanelImageHosts
    let fetcher: PanelImageFetcher
    let slots = LookupSlots(limit: PanelImages.maxLoads)
    var cache = PanelImageCache()
    var loads: [PanelImageCache.Key: Task<PanelImage, Never>] = [:]
}
