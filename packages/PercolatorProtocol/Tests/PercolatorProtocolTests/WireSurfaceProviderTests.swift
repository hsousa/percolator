import Foundation
import Testing
@testable import PercolatorProtocol

/// The provider pins (#220).
extension WireSurfaceTests {
    /// The provider types' encoded keys with every field set, and the provider event payloads'; pinned from version 39,
    /// which added them.
    static let providerFieldSurfaces: [Int: [String: [String]]] = [
        39: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
        ],
        40: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
        ],
        41: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
        ],
        42: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
        ],
        43: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        44: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        45: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        46: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        47: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        48: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        49: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        50: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        51: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        52: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        53: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        54: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        55: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        56: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        57: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["names", "provider"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        58: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        59: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        60: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        61: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        62: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        63: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        64: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        65: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        66: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        67: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        68: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        69: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        70: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        71: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        72: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        73: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        74: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        75: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        76: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        77: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        78: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        79: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        80: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        81: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        82: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        83: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
        84: [
            "ProviderInfo": [
                "askQuestion", "available", "backgroundTasks", "cost", "displayName", "effortLevels", "fork", "icon", "id", "liveSettings", "loginNeedsCode",
                "permissionModes", "slashCommands", "terminalHandoff", "unavailableReason", "usageURL", "usageWindows", "version",
            ],
            "ModeInfo": ["dangerous", "label", "value"],
            "UsageWindow": ["durationMinutes", "resetsAt", "utilization"],
            "modelCatalog": ["models", "provider"],
            "slashCommands": ["details", "names", "provider"],
            "SlashCommandDetail": ["argumentHint", "description", "name"],
            "LinkPreview": ["author", "date", "detail", "fetchedAt", "kind", "number", "state", "subtitle", "title", "url"],
            "LinkPreviewParams": ["url"],
        ],
    ]

    @Test func currentVersionMatchesItsPinnedProviderFields() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        func payloadKeys(_ event: Event) throws -> [String] {
            let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(Envelope.event(SequencedEvent(seq: 1, event: event))))
            return ((json as? [String: Any])?["payload"] as? [String: Any])?.keys.sorted() ?? []
        }
        let info = ProviderInfo(
            id: .claude, displayName: "Claude", available: false, unavailableReason: "r", version: "1",
            permissionModes: [ModeInfo(value: "v", label: "l", dangerous: true)], effortLevels: ["low"],
            usageURL: URL(string: "https://example.com/usage"), icon: "claude"
        )
        let current = try [
            "ProviderInfo": keys(info),
            "ModeInfo": keys(ModeInfo(value: "v", label: "l", dangerous: true)),
            "UsageWindow": keys(UsageWindow(utilization: 0.1, resetsAt: Date(timeIntervalSince1970: 0), durationMinutes: 300)),
            "modelCatalog": payloadKeys(.modelCatalogUpdated(provider: .claude, models: [])),
            "slashCommands": payloadKeys(.slashCommandsUpdated(provider: .claude, names: [], details: [SlashCommandDetail(name: "n")])),
            "SlashCommandDetail": keys(SlashCommandDetail(name: "n", description: "d", argumentHint: "h")),
            "LinkPreview": keys(LinkPreview(
                url: "u", kind: .generic, title: "t", subtitle: "s", detail: "d", number: 1, state: .open, author: "a",
                date: Date(timeIntervalSince1970: 0), fetchedAt: Date(timeIntervalSince1970: 0)
            )),
            "LinkPreviewParams": keys(LinkPreviewParams(url: "u")),
        ]
        #expect(Self.providerFieldSurfaces[ProtocolVersion.current] == current)
        #expect(LinkPreviewKind.allCases.map(\.rawValue) == ["githubIssue", "githubPullRequest", "githubRepo", "githubCommit", "generic"])
        #expect(LinkPreviewState.allCases.map(\.rawValue) == ["open", "closed", "merged", "draft"])
    }
}
