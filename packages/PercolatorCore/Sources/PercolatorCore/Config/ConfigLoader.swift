import Foundation

public struct ConfigIssue: Sendable, Equatable {
    public var file: String
    public var message: String
}

/// Reads defaults → global → `<repo>/.percolator.json` → `<repo>/.percolator.local.json`.
/// Never throws: broken layers are skipped and reported as issues.
public struct ConfigLoader: Sendable {
    let paths: PercolatorPaths

    public init(paths: PercolatorPaths) {
        self.paths = paths
    }

    public func load(repositoryRoot: URL?) -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        var issues: [ConfigIssue] = []
        var layers: [(url: URL, isRepository: Bool)] = [(paths.configFile, false)]
        if let repositoryRoot {
            layers.append((repositoryRoot.appending(path: ".percolator.json"), true))
            layers.append((repositoryRoot.appending(path: ".percolator.local.json"), true))
        }
        var merged = PercolatorConfig()
        for layer in layers {
            guard var config = read(layer.url, issues: &issues) else { continue }
            if layer.isRepository, config.claude != nil {
                issues.append(ConfigIssue(file: layer.url.path, message: #""claude" is only allowed in the global config; ignored"#))
                config.claude = nil
            }
            merged = merged.merging(config)
        }
        return (ResolvedConfig(merged), issues)
    }

    private func read(_ url: URL, issues: inout [ConfigIssue]) -> PercolatorConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let decoder = JSONDecoder()
            decoder.allowsJSON5 = true
            let config = try decoder.decode(PercolatorConfig.self, from: data)
            if let object = try JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any] {
                for key in object.keys.sorted() where !PercolatorConfig.knownKeys.contains(key) {
                    issues.append(ConfigIssue(file: url.path, message: #"Unknown key "\#(key)""#))
                }
            }
            return config
        } catch {
            issues.append(ConfigIssue(file: url.path, message: "Invalid config: \(error.localizedDescription)"))
            return nil
        }
    }
}
