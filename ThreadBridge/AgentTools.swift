import Foundation

enum AgentTool: String, CaseIterable {
    case register = "register_profile_deck_agent"
    case agents = "list_profile_deck_agents"
    case send = "send_profile_deck_message"
    case inbox = "read_profile_deck_inbox"
    case acknowledge = "acknowledge_profile_deck_message"

    var definition: [String: Any] {
        let uuid = ["type": "string", "format": "uuid"]
        let identity: [String: Any] = ["agent_id": uuid, "agent_key": ["type": "string", "minLength": 72, "maxLength": 72]]
        let identityKeys = ["agent_id", "agent_key"]
        let description: String
        let parameters: [String: Any]
        let required: [String]
        switch self {
        case .register:
            description = "Register this participating agent for 15 minutes. Keep its returned agent key private. Supply the same agent ID and key to refresh its lease."
            parameters = identity.merging(["label": ["type": "string", "minLength": 1, "maxLength": 120],
                                           "thread_url": ["type": "string", "maxLength": 4096]]) { first, _ in first }
            required = []
        case .agents:
            description = "List agents with active Profile Deck coordination leases. A lease is an agent check-in, not proof of an executing task."
            parameters = [:]; required = []
        case .send:
            description = "Queue a local message for a registered peer. Retry the same request ID to avoid duplicate messages and read its acknowledgement state. The recipient checks its own inbox."
            parameters = identity.merging(["recipient_agent_id": uuid, "request_id": uuid,
                                           "message": ["type": "string", "minLength": 1, "maxLength": 8192]]) { first, _ in first }
            required = identityKeys + ["recipient_agent_id", "request_id", "message"]
        case .inbox:
            description = "Read this agent's pending local messages without acknowledging them. Follow nextCursor for the next page."
            parameters = identity.merging(["after": ["type": "integer", "minimum": 0],
                                           "limit": ["type": "integer", "minimum": 1, "maximum": 50]]) { first, _ in first }
            required = identityKeys
        case .acknowledge:
            description = "Acknowledge this agent received a local message. A receipt does not indicate task completion."
            parameters = identity.merging(["message_id": ["type": "integer", "minimum": 1]]) { first, _ in first }
            required = identityKeys + ["message_id"]
        }
        let reads = self == .agents || self == .inbox
        return [
            "name": rawValue, "description": description,
            "annotations": ["readOnlyHint": reads, "destructiveHint": false,
                            "idempotentHint": self != .register, "openWorldHint": false],
            "inputSchema": ["type": "object", "properties": parameters, "required": required, "additionalProperties": false]
        ]
    }

    func run(_ arguments: [String: Any]) throws -> [String: Any] {
        let candidates = try profiles()
        let caller = try registeredCaller(in: candidates)
        guard let callerID = caller.id else { throw BridgeError.unregisteredCaller }
        let enabled = Set(candidates.compactMap { $0.id?.uuidString.lowercased() })
        let mailbox = try AgentMailbox(registryPath: registryPath, profileID: callerID.uuidString.lowercased(), enabledProfiles: enabled)
        defer { mailbox.close() }
        switch self {
        case .register:
            var link: String?
            if let value = arguments["thread_url"] {
                guard let url = value as? String else { throw BridgeError.invalidLink }
                link = try "codex://threads/" + threadID(url)
            }
            return try mailbox.register(arguments, threadURL: link)
        case .agents: return try mailbox.agents()
        case .send: return try mailbox.send(arguments)
        case .inbox: return try mailbox.inbox(arguments)
        case .acknowledge: return try mailbox.acknowledge(arguments)
        }
    }
}
