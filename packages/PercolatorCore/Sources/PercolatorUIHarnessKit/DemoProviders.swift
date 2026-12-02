import Foundation

/// What the demo world's providers answer (#1213), written into the daemon home's `demo-providers/` for the checked-in
/// fakes: `claude/<subtype>.json` (a control request's `response`: `initialize` = catalog + plan, `get_usage` = the
/// windows) for `fake-claude`, `codex/<method with / as ->.json` (a JSON-RPC `result`) for `fake-codex`. Both in the
/// shapes the real CLIs answer (recorded: Claude's `initialize`/`get_usage`, `Fixtures/codex/catalog.jsonl`), so the
/// daemon reads them through its real launch and catalog-probe paths. One line per file: the fakes print it inside one.
enum DemoProviders {
    static let directoryName = "demo-providers"

    /// Writes both providers' answers; a provider the world leaves out gets none (its fake answers nothing).
    static func write(_ world: DemoWorld, into home: URL, now: Date = Date()) throws {
        let root = home.appending(path: directoryName, directoryHint: .isDirectory)
        if let claude = world.providers?.claude { try write(claudeAnswers(claude, now: now), into: root.appending(path: "claude")) }
        if let codex = world.providers?.codex { try write(codexAnswers(codex, now: now), into: root.appending(path: "codex")) }
    }

    private static func write(_ answers: [String: [String: Any]], into directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, object) in answers {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            try data.write(to: directory.appending(path: "\(name).json"))
        }
    }

    // MARK: Claude

    /// `initialize`: the catalog (`models[]`), the plan (`account.subscriptionType`), no commands; `get_usage`: the
    /// windows in percent with ISO 8601 reset times.
    static func claudeAnswers(_ provider: DemoWorld.Provider, now: Date) -> [String: [String: Any]] {
        var initialize: [String: Any] = [
            "commands": [], "models": provider.models.map { model in
                var entry: [String: Any] = ["value": model.value, "displayName": model.displayName]
                entry["resolvedModel"] = model.resolvedModel
                entry["description"] = model.description
                if let efforts = model.effortLevels { entry["supportsEffort"] = true; entry["supportedEffortLevels"] = efforts }
                return entry
            },
        ]
        if let plan = provider.plan { initialize["account"] = ["subscriptionType": plan] }
        var answers = ["initialize": initialize]
        if let usage = provider.usage {
            let iso = ISO8601DateFormatter()
            func window(_ window: DemoWorld.Usage.Window) -> [String: Any] {
                ["utilization": window.utilization * 100, "resets_at": iso.string(from: resetsAt(window, now: now))]
            }
            answers["get_usage"] = [
                "rate_limits_available": true,
                "rate_limits": ["five_hour": window(usage.fiveHour), "seven_day": window(usage.sevenDay)],
            ]
        }
        return answers
    }

    // MARK: Codex

    /// `initialize`, `model/list` (the first entry the default), `account/read` (a ChatGPT account on the plan) and
    /// `account/rateLimits/read` (five-hour `primary`, weekly `secondary`, percent, Unix reset times).
    static func codexAnswers(_ provider: DemoWorld.Provider, now: Date) -> [String: [String: Any]] {
        var answers: [String: [String: Any]] = [
            "initialize": ["userAgent": "codex-demo", "platformFamily": "unix", "platformOs": "macos"],
            "model-list": [
                "nextCursor": NSNull(),
                "data": provider.models.enumerated().map { index, model in
                    var entry: [String: Any] = [
                        "id": model.value, "model": model.resolvedModel ?? model.value, "displayName": model.displayName,
                        "hidden": false, "isDefault": index == 0,
                        "supportedReasoningEfforts": (model.effortLevels ?? []).map { ["reasoningEffort": $0] },
                    ]
                    entry["description"] = model.description
                    return entry
                },
            ],
        ]
        var account: [String: Any] = ["type": "chatgpt", "email": "demo@example.com"]
        account["planType"] = provider.plan
        answers["account-read"] = ["account": account, "requiresOpenaiAuth": true]
        if let usage = provider.usage {
            func window(_ window: DemoWorld.Usage.Window, minutes: Int) -> [String: Any] {
                ["usedPercent": window.utilization * 100, "windowDurationMins": minutes,
                 "resetsAt": Int(resetsAt(window, now: now).timeIntervalSince1970)]
            }
            answers["account-rateLimits-read"] = [
                "rateLimits": [
                    "limitId": "codex", "primary": window(usage.fiveHour, minutes: 300), "secondary": window(usage.sevenDay, minutes: 10_080),
                    "rateLimitReachedType": NSNull(),
                ],
            ]
        }
        return answers
    }

    private static func resetsAt(_ window: DemoWorld.Usage.Window, now: Date) -> Date {
        now.addingTimeInterval(Double(window.resetsInMinutes) * 60)
    }
}
