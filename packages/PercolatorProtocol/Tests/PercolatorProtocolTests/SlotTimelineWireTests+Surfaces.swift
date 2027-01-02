import Foundation
@testable import PercolatorProtocol

/// Per-version field pins (split out to keep the suite under SwiftLint's type body limit).
extension SlotTimelineWireTests {
    static let fieldSurfaces: [Int: [String: [String]]] = [
        99: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        100: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        101: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        102: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        103: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        104: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        105: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        106: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        107: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        108: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        109: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        110: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        111: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        112: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        113: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        114: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        115: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        116: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        117: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        118: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        119: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        120: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        121: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        122: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        123: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        124: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        125: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        126: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        127: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        128: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        129: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        130: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        131: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        132: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        133: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        134: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        135: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        136: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        137: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        138: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        139: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        140: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        141: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        142: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        143: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        144: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        145: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        146: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        147: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        148: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        149: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        150: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        151: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        152: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        153: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        154: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        155: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        156: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        157: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        158: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        159: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        160: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        161: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        162: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        163: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        164: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        165: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        166: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        167: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        168: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        169: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        170: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        171: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        172: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        173: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        174: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        175: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        176: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        177: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        178: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        179: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        180: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        181: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        182: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        183: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        184: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        185: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        186: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        187: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        188: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        189: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        190: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        191: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        192: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        193: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        194: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        195: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        196: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        197: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        198: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        199: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        200: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        201: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        202: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        203: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        204: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        205: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        206: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        207: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        208: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        209: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        210: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        211: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        212: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        213: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        214: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        215: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        216: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        217: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        218: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        219: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        220: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        221: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        222: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        223: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        224: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        225: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        226: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        227: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        228: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        229: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        230: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        231: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        232: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        233: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        234: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        235: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        236: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        237: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        238: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        239: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "parent", "pid", "pool", "project", "seq", "startedAt", "weight", "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "parent", "pool", "project", "sessionID", "startedAt",
                "worktree",
            ],
        ],
        240: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "sessionID",
                "startedAt", "worktree",
            ],
        ],
        241: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "sessionID",
                "startedAt", "worktree",
            ],
        ],
        242: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "sessionID",
                "startedAt", "worktree",
            ],
        ],
        243: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "sessionID",
                "startedAt", "worktree",
            ],
        ],
        244: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        245: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        246: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        247: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        248: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        249: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        250: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        251: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        252: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        253: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        254: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        255: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        256: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        257: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        258: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        259: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        260: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        261: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        262: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        263: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        264: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        265: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        266: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        267: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        268: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        269: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        270: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        271: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        272: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
        273: [
            "SlotFollowParams": ["jobID"],
            "SlotTimelineMeta": [
                "command", "enqueuedAt", "label", "maxIdle", "maxRun", "mergeQueue", "parent", "pid", "pool", "project", "seq", "startedAt", "weight",
                "worktree",
            ],
            "SlotTimelineEvent": ["at", "exit", "kind", "message", "name", "output", "path", "result", "seconds", "suite"],
            "SlotTimelineSample": ["at", "cpuPercent", "footprintBytes", "processes"],
            "SlotTimelineSnapshot": ["ended", "events", "exit", "followID", "jobID", "lines", "meta", "samples", "trimmed"],
            "SlotTimelineDelta": ["ended", "events", "exit", "followID", "jobID", "lines", "samples", "skipped"],
            "SlotTimelineSummary": [
                "command", "ended", "endedAt", "enqueuedAt", "exit", "jobID", "label", "mergeQueue", "parent", "pool", "project", "rerun",
                "rerunOf", "sessionID", "startedAt", "worktree",
            ],
        ],
    ]
}
