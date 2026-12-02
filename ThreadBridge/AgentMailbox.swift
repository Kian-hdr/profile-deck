import CryptoKit
import Darwin
import Foundation
import SQLite3

enum AgentMailboxError: LocalizedError {
    case unavailable, invalidArgument, invalidIdentity, unavailableRecipient, conflictingRequest, capacity

    var errorDescription: String? {
        switch self {
        case .unavailable: "Profile Deck's local coordination store is unavailable. Retry with the same request ID."
        case .invalidArgument: "Use the documented agent IDs, message limits and cursor."
        case .invalidIdentity: "Use this agent's ID and key from its registration. Agent keys are scoped to their original profile."
        case .unavailableRecipient: "That agent is unavailable. Refresh the list of active Profile Deck agents."
        case .conflictingRequest: "This request ID was already used with a different recipient or message."
        case .capacity: "This agent or mailbox has reached its limit. Acknowledge pending messages or retry later."
        }
    }
}

struct AgentMailbox {
    private let connection: OpaquePointer
    let profileID: String
    let enabledProfiles: Set<String>

    private static let lifetime: Int64 = 7 * 24 * 60 * 60
    private static let lease: Int64 = 15 * 60
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(registryPath: String, profileID: String, enabledProfiles: Set<String>) throws {
        let url = URL(fileURLWithPath: registryPath).deletingLastPathComponent().appendingPathComponent("Agent Coordination.sqlite")
        let path = url.path
        let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        if descriptor >= 0 { Darwin.close(descriptor) }
        else if errno != EEXIST { throw AgentMailboxError.unavailable }
        var metadata = stat()
        guard lstat(path, &metadata) == 0, metadata.st_uid == getuid(),
              metadata.st_mode & S_IFMT == S_IFREG, metadata.st_mode & 0o077 == 0 else {
            throw AgentMailboxError.unavailable
        }
        var database: OpaquePointer?
        guard sqlite3_open_v2(path, &database, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let database else {
            if let database { sqlite3_close(database) }
            throw AgentMailboxError.unavailable
        }
        sqlite3_busy_timeout(database, 1_000)
        if sqlite3_exec(database, """
            CREATE TABLE IF NOT EXISTS agents (
                id TEXT PRIMARY KEY, profile TEXT NOT NULL, key_hash TEXT NOT NULL,
                label TEXT NOT NULL, thread_url TEXT, active_until INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS messages (
                sequence INTEGER PRIMARY KEY AUTOINCREMENT, sender TEXT NOT NULL, recipient TEXT NOT NULL,
                request_id TEXT NOT NULL, body TEXT NOT NULL, queued_at INTEGER NOT NULL, ack_at INTEGER,
                UNIQUE(sender, request_id));
            CREATE INDEX IF NOT EXISTS mailbox_recipient ON messages(recipient, sequence);
            CREATE INDEX IF NOT EXISTS mailbox_sender ON messages(sender, sequence);
            CREATE INDEX IF NOT EXISTS mailbox_age ON messages(queued_at);
            """, nil, nil, nil) != SQLITE_OK {
            sqlite3_close(database)
            throw AgentMailboxError.unavailable
        }
        connection = database
        self.profileID = profileID
        self.enabledProfiles = enabledProfiles
    }

    func close() { sqlite3_close(connection) }

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    private func query(_ sql: String, _ parameters: [String] = []) throws -> [[String: Any]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw AgentMailboxError.unavailable
        }
        defer { sqlite3_finalize(statement) }
        for (index, parameter) in parameters.enumerated() {
            guard sqlite3_bind_text(statement, Int32(index + 1), parameter, -1, Self.transient) == SQLITE_OK else {
                throw AgentMailboxError.unavailable
            }
        }
        var rows: [[String: Any]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                var row: [String: Any] = [:]
                for column in 0..<sqlite3_column_count(statement) {
                    let name = String(cString: sqlite3_column_name(statement, column))
                    switch sqlite3_column_type(statement, column) {
                    case SQLITE_TEXT:
                        if let value = sqlite3_column_text(statement, column) { row[name] = String(cString: value) }
                    case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, column)
                    default: break
                    }
                }
                rows.append(row)
            default: throw AgentMailboxError.unavailable
            }
        }
    }

    private func write<T>(_ operation: () throws -> T) throws -> T {
        _ = try query("BEGIN IMMEDIATE")
        do {
            let result = try operation()
            _ = try query("COMMIT")
            return result
        } catch {
            _ = try? query("ROLLBACK")
            throw error
        }
    }

    static func uuid(_ value: Any?) throws -> String {
        guard let value = value as? String, let id = UUID(uuidString: value) else { throw AgentMailboxError.invalidArgument }
        return id.uuidString.lowercased()
    }

    private static func digest(_ key: String) -> String {
        SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func authenticate(_ arguments: [String: Any]) throws -> String {
        guard let agent = try? Self.uuid(arguments["agent_id"]),
              let key = arguments["agent_key"] as? String, key.utf8.count == 72,
              try !query("SELECT 1 FROM agents WHERE id=? AND profile=? AND key_hash=? AND active_until>=?",
                         [agent, profileID, Self.digest(key), String(now - Self.lifetime)]).isEmpty else {
            throw AgentMailboxError.invalidIdentity
        }
        return agent
    }

    func register(_ arguments: [String: Any], threadURL: String?) throws -> [String: Any] {
        try write {
            _ = try query("DELETE FROM messages WHERE queued_at < ?", [String(now - Self.lifetime)])
            _ = try query("DELETE FROM agents WHERE active_until < ? AND id NOT IN (SELECT sender FROM messages UNION SELECT recipient FROM messages)",
                          [String(now - Self.lifetime)])
            let activeUntil = now + Self.lease
            if arguments["agent_id"] != nil || arguments["agent_key"] != nil {
                let agent = try authenticate(arguments)
                _ = try query("UPDATE agents SET active_until=? WHERE id=?", [String(activeUntil), agent])
                return ["agentId": agent, "profileId": profileID, "activeUntil": activeUntil]
            }
            guard let raw = arguments["label"] as? String else { throw AgentMailboxError.invalidArgument }
            let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...120).contains(label.utf8.count), !label.contains("\0") else { throw AgentMailboxError.invalidArgument }
            let count = try query("SELECT COUNT(*) AS count FROM agents WHERE profile=? AND active_until>=?",
                                  [profileID, String(now - Self.lifetime)]).first?["count"] as? Int64 ?? 0
            let total = try query("SELECT COUNT(*) AS count FROM agents").first?["count"] as? Int64 ?? 0
            guard count < 500, total < 2_000 else { throw AgentMailboxError.capacity }
            let agent = UUID().uuidString.lowercased()
            let key = UUID().uuidString.lowercased() + UUID().uuidString.lowercased()
            _ = try query("INSERT INTO agents VALUES (?, ?, ?, ?, NULLIF(?, ''), ?)",
                          [agent, profileID, Self.digest(key), label, threadURL ?? "", String(activeUntil)])
            return ["agentId": agent, "agentKey": key, "profileId": profileID, "activeUntil": activeUntil]
        }
    }

    func agents() throws -> [String: Any] {
        let rows = try query("""
            SELECT id AS agentId, profile AS profileId, label, thread_url AS threadURL, active_until AS activeUntil
            FROM agents WHERE active_until>=? ORDER BY active_until DESC, id LIMIT 200
            """, [String(now)])
        return ["agents": rows.filter { ($0["profileId"] as? String).map(enabledProfiles.contains) == true }]
    }

    func send(_ arguments: [String: Any]) throws -> [String: Any] {
        let recipient = try Self.uuid(arguments["recipient_agent_id"])
        let requestID = try Self.uuid(arguments["request_id"])
        guard let body = arguments["message"] as? String, (1...8192).contains(body.utf8.count), !body.contains("\0") else {
            throw AgentMailboxError.invalidArgument
        }
        return try write {
            let sender = try authenticate(arguments)
            _ = try query("DELETE FROM messages WHERE queued_at < ?", [String(now - Self.lifetime)])
            let prior = try query("SELECT sequence, recipient, body, ack_at FROM messages WHERE sender=? AND request_id=?", [sender, requestID]).first
            if let prior {
                guard prior["recipient"] as? String == recipient, prior["body"] as? String == body else {
                    throw AgentMailboxError.conflictingRequest
                }
                return ["messageId": prior["sequence"] as? Int64 ?? 0, "state": prior["ack_at"] == nil ? "queued" : "acknowledged"]
            }
            guard let target = try query("SELECT profile FROM agents WHERE id=? AND active_until>=?", [recipient, String(now)])
                .first?["profile"] as? String, enabledProfiles.contains(target) else {
                throw AgentMailboxError.unavailableRecipient
            }
            let pending = try query("SELECT COUNT(*) AS count FROM messages WHERE recipient=? AND ack_at IS NULL AND queued_at>=?",
                                    [recipient, String(now - Self.lifetime)]).first?["count"] as? Int64 ?? 0
            let sent = try query("SELECT COUNT(*) AS count FROM messages WHERE sender=? AND queued_at>=?",
                                 [sender, String(now - Self.lifetime)]).first?["count"] as? Int64 ?? 0
            let total = try query("SELECT COUNT(*) AS count FROM messages").first?["count"] as? Int64 ?? 0
            guard pending < 200, sent < 500, total < 10_000 else { throw AgentMailboxError.capacity }
            _ = try query("INSERT INTO messages(sender, recipient, request_id, body, queued_at) VALUES (?, ?, ?, ?, ?)",
                          [sender, recipient, requestID, body, String(now)])
            return ["messageId": sqlite3_last_insert_rowid(connection), "state": "queued"]
        }
    }

    func inbox(_ arguments: [String: Any]) throws -> [String: Any] {
        let agent = try authenticate(arguments)
        let after = arguments["after"] as? Int64 ?? 0
        let limit = arguments["limit"] as? Int ?? 20
        guard after >= 0, (1...50).contains(limit) else { throw AgentMailboxError.invalidArgument }
        let rows = try query("""
            SELECT m.sequence AS messageId, m.sender AS senderAgentId, a.profile AS senderProfileId,
                   m.body AS message, m.queued_at AS queuedAt FROM messages m JOIN agents a ON a.id=m.sender
            WHERE m.recipient=? AND m.sequence>? AND m.ack_at IS NULL AND m.queued_at>=?
            ORDER BY m.sequence LIMIT ?
            """, [agent, String(after), String(now - Self.lifetime), String(limit + 1)])
        let page = Array(rows.prefix(limit))
        var result: [String: Any] = ["messages": page.filter { ($0["senderProfileId"] as? String).map(enabledProfiles.contains) == true }]
        if rows.count > limit, let cursor = page.last?["messageId"] { result["nextCursor"] = cursor }
        return result
    }

    func acknowledge(_ arguments: [String: Any]) throws -> [String: Any] {
        guard let id = arguments["message_id"] as? Int64, id > 0 else { throw AgentMailboxError.invalidArgument }
        return try write {
            let agent = try authenticate(arguments)
            guard let source = try query("""
                SELECT a.profile FROM messages m JOIN agents a ON a.id=m.sender
                WHERE m.recipient=? AND m.sequence=? AND m.queued_at>=?
                """, [agent, String(id), String(now - Self.lifetime)]).first?["profile"] as? String,
                enabledProfiles.contains(source) else { throw AgentMailboxError.invalidArgument }
            _ = try query("UPDATE messages SET ack_at=COALESCE(ack_at, ?) WHERE recipient=? AND sequence=?",
                          [String(now), agent, String(id)])
            return ["messageId": id, "state": "acknowledged"]
        }
    }
}
