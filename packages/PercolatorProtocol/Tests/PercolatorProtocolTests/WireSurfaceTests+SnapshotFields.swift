import Foundation
import Testing
@testable import PercolatorProtocol

/// `Project`'s and `Snapshot`'s encoded keys, pinned per version.
extension WireSurfaceTests {
    /// `Project`'s and `Snapshot`'s encoded keys with every field set; pinned from version 35, which added their
    /// `slashCommands` (#197).
    static let projectAndSnapshotFields: [Int: [String: [String]]] = [
        35: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        36: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        37: [
            "Project": ["agentDefaults", "defaultAccountID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        38: [
            "Project": ["agentDefaults", "defaultAccountID", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint", "trustedConfigHash"],
            "Snapshot": ["accounts", "defaultAccountID", "modelCatalog", "projectGrouping", "projects", "sessions", "slashCommands", "usage"],
        ],
        39: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        40: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        41: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        42: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        43: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "modelCatalogs", "projectGrouping", "projects", "providers", "sessions",
                "slashCommands", "usage",
            ],
        ],
        44: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        45: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        46: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        47: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        48: [
            "Project": [
                "agentDefaults", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "slashCommands", "tint",
                "trustedConfigHash",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        49: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        50: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        51: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        52: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        53: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        54: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        55: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        56: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        57: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommands", "usage",
            ],
        ],
        58: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        59: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        60: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        61: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        62: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        63: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        64: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "modelCatalogs", "projectGrouping", "projects", "providers",
                "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        65: [
            "Project": [
                "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projectGrouping", "projects",
                "providers", "sessions", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        66: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        67: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        68: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        69: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        70: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        71: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        72: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        73: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        74: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        75: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        76: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        77: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        78: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        79: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        80: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        81: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        82: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        83: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        84: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        85: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        86: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        87: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        88: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        89: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        90: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        91: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        92: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        93: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        94: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        95: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        96: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        97: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        98: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        99: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        100: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        101: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        102: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        103: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        104: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        105: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        106: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        107: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        108: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        109: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        110: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        111: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommands", "usage",
            ],
        ],
        112: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "modelCatalogs", "projects", "providers",
                "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        113: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        114: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        115: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        116: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        117: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "homeSessionID", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        118: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        119: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        120: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        121: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        122: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        123: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        124: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        125: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        126: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        127: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        128: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        129: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        130: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        131: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        132: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        133: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        134: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        135: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        136: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        137: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        138: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        139: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        140: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        141: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        142: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        143: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        144: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        145: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        146: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        147: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        148: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        149: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage",
            ],
        ],
        150: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        151: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        152: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        153: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        154: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        155: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        156: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        157: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        158: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        159: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        160: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        161: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        162: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        163: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        164: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        165: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        166: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        167: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        168: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        169: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        170: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        171: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        172: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        173: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        174: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        175: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        176: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        177: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        178: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        179: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        180: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        181: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        182: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        183: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        184: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        185: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        186: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        187: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        188: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        189: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        190: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        191: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        192: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        193: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        194: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        195: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        196: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        197: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        198: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        199: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        200: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        201: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        202: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        203: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        204: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        205: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        206: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        207: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        208: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        209: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        210: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        211: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        212: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        213: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        214: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        215: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        216: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        217: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        218: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        219: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        220: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        221: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        222: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        223: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        224: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        225: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        226: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        227: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        228: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        229: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        230: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        231: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        232: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        233: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        234: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        235: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        236: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        237: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        238: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        239: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        240: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        241: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        242: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        243: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        244: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        245: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        246: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        247: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        248: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        249: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        250: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        251: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        252: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        253: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        254: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        255: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        256: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        257: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        258: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        259: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        260: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        261: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        262: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        263: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        264: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        265: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        266: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        267: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        268: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        269: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        270: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        271: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        272: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        273: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        274: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        275: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        276: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        277: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        278: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        279: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
        280: [
            "Project": [
                "createdAt", "defaultAccountID", "defaultProvider", "detected", "id", "isGitRepository", "name", "path", "remotes", "settings", "setup", "slashCommands",
                "trustedConfigHash", "uiTestsScreen", "userSettings", "workspaceSessionID", "xcode",
            ],
            "Snapshot": [
                "accounts", "databaseProblem", "defaultAccountID", "defaultAccountIDs", "drain", "fullDiskAccess", "hostSettings", "lowSpaceVolumes", "mergeQueues", "modelCatalogs", "projectClones", "projects",
                "providers", "sessions", "sidebar", "slashCommandDetails", "slashCommandUsage", "slashCommands", "usage", "vmImage",
            ],
        ],
    ]

    @Test func currentVersionMatchesItsPinnedProjectAndSnapshotFields() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let project = Project(
            id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/p", isGitRepository: true,
            trustedConfigHash: "hash", tint: "#112233", defaultAccountID: "work", agentDefaults: AgentSettings(model: "m"),
            slashCommands: [.claude: ["deploy"]], defaultProvider: .claude,
            settings: ProjectSettings(), userSettings: ProjectUserSettings(), createdAt: Date(timeIntervalSince1970: 0), xcode: "27.2", uiTestsScreen: true,
            remotes: [GitRemote(name: "origin", url: "u")], workspaceSessionID: SessionID(host: HostID(rawValue: "h"), local: "s"), detected: ProjectDetection(), setup: ProjectSetup()
        )
        let snapshot = Snapshot(
            projects: [project], sessions: [], accounts: [], usage: [:], providers: [ProviderInfo.unknown("x")], modelCatalogs: [.claude: []],
            sidebar: SidebarLayout(), defaultAccountID: "work", defaultAccountIDs: [.claude: "work"], slashCommands: [.claude: ["compact"]],
            fullDiskAccess: true, slashCommandDetails: [.claude: [SlashCommandDetail(name: "compact")]], hostSettings: HostSettingsWireTests.sample,
            drain: DaemonDrain(action: .quit, blockers: []),
            slashCommandUsage: [.claude: ["compact": SlashCommandUse(score: 1, at: Date(timeIntervalSince1970: 0))]],
            lowSpaceVolumes: [DiskLowVolume(volumePath: "/", freeBytes: 1, thresholdBytes: 2)], vmImage: VMImageState(),
            databaseProblem: DatabaseProblem(reason: .openFailed, detail: "d"), mergeQueues: [MergeQueueWireTests.queue],
            projectClones: [ProjectClone(id: "c", url: "u", path: "/p")]
        )
        let current = try ["Project": keys(project), "Snapshot": keys(snapshot)]
        #expect(Self.projectAndSnapshotFields[ProtocolVersion.current] == current)
    }
}
