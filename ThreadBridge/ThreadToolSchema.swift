import Foundation

private let readOnlyAnnotations = ["readOnlyHint": true, "destructiveHint": false,
                                   "idempotentHint": true, "openWorldHint": false]

@MainActor let instanceTool: [String: Any] = [
    "name": "list_profile_deck_instances",
    "description": "Identify your Profile Deck profile and its enabled peers. Reports observed native client presence separately from agent or task activity.",
    "annotations": readOnlyAnnotations,
    "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false]
]

@MainActor let threadListTool: [String: Any] = [
    "name": "list_profile_deck_threads",
    "description": "Find local Codex threads in an enabled Profile Deck profile. Use the returned URL with read_local_thread. Results are local history, not a live-task inventory.",
    "annotations": readOnlyAnnotations,
    "inputSchema": [
        "type": "object", "required": ["profile_id"], "additionalProperties": false,
        "properties": [
            "profile_id": ["type": "string", "format": "uuid"],
            "limit": ["type": "integer", "minimum": 1, "maximum": 50],
            "cursor": ["type": "string", "maxLength": 4096],
            "query": ["type": "string", "minLength": 1, "maxLength": 256],
            "archived": ["type": "boolean"]
        ]
    ]
]

@MainActor let threadReadTool: [String: Any] = [
    "name": "read_local_thread",
    "description": "Use when the user pastes a codex://threads/... link to reference another task, including when the current profile cannot find it. Reads user and assistant text from enabled local Profile Deck instances. Follow the returned next offset for long threads.",
    "annotations": readOnlyAnnotations,
    "inputSchema": ["type": "object", "properties": [
        "url": ["type": "string", "description": "codex://threads/<thread-id> link"],
        "offset": ["type": "integer", "minimum": 0, "description": "Character offset, default 0"],
        "limit": ["type": "integer", "minimum": 1, "maximum": 80000, "description": "Maximum characters returned, default 80000"]
    ], "required": ["url"]]
]
