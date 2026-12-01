import Foundation
import SQLite3
import Darwin

// A local MCP server. It never writes provider configuration or a thread, and
// intentionally exposes no tool for starting, resuming, or modifying a task.
private struct ProfileRecord {
    let name: String
    let home: String
    let app: String
}

private enum BridgeError: LocalizedError {
    case invalidLink, invalidRange, unavailable, notFound, ambiguous, tooLarge, unsupported
    var errorDescription: String? {
        switch self {
        case .invalidLink: "Use a codex://threads/<thread-id> link from a local Codex task."
        case .invalidRange: "Use a nonnegative offset and a limit from 1 to 80000 characters."
        case .unavailable: "The local Profile Deck registry or source Codex reader is unavailable."
        case .notFound: "This thread was not found in a registered local Profile Deck instance. Cloud-only and ChatGPT conversation links are not supported."
        case .ambiguous: "More than one registered profile has this thread ID. Open the original thread in its own profile."
        case .tooLarge: "The thread exceeds the local text transfer limit. Prepare a reviewed handoff or a shorter source excerpt."
        case .unsupported: "This Codex version did not return readable user and assistant messages."
        }
    }
}

private func threadID(_ link: String) throws -> String {
    var candidate = link.trimmingCharacters(in: .whitespacesAndNewlines)
    guard candidate.utf8.count <= 4_096 else { throw BridgeError.invalidLink }
    // Copying a formatted reference can produce [title](URL), <URL>, or a code span.
    if candidate.hasPrefix("["), candidate.hasSuffix(")"), let separator = candidate.range(of: "](", options: .backwards) {
        candidate = String(candidate[separator.upperBound..<candidate.index(before: candidate.endIndex)])
    }
    if (candidate.hasPrefix("<") && candidate.hasSuffix(">")) ||
       (candidate.hasPrefix("`") && candidate.hasSuffix("`")) {
        candidate = String(candidate.dropFirst().dropLast())
    }
    guard let url = URLComponents(string: candidate),
          url.scheme?.lowercased() == "codex", url.host?.lowercased() == "threads",
          url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
          url.path.split(separator: "/").count == 1,
          let part = url.path.split(separator: "/").first,
          let uuid = UUID(uuidString: String(part)) else { throw BridgeError.invalidLink }
    return uuid.uuidString.lowercased()
}

private func profiles() throws -> [ProfileRecord] {
    let path = ProcessInfo.processInfo.environment["PROFILE_DECK_DATABASE"] ??
        (NSHomeDirectory() + "/Library/Application Support/Profile Deck/deck.sqlite")
    var db: OpaquePointer?
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
          let db else { if let db { sqlite3_close(db) }; throw BridgeError.unavailable }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 75)
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8_388_608)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT payload FROM deck_state WHERE id=1 AND schema_version=1", -1, &statement, nil) == SQLITE_OK else { throw BridgeError.unavailable }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW,
          let bytes = sqlite3_column_blob(statement, 0),
          let document = try JSONSerialization.jsonObject(with: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))) as? [String: Any],
          let rows = document["profiles"] as? [[String: Any]] else { throw BridgeError.unavailable }
    return rows.compactMap { row in
        guard row["localThreadLinksEnabled"] as? Bool != false,
              let name = row["name"] as? String, let home = row["homePath"] as? String,
              let app = row["appPath"] as? String, home.hasPrefix("/"), app.hasPrefix("/") else { return nil }
        return ProfileRecord(name: name,
                             home: URL(fileURLWithPath: home).standardizedFileURL.resolvingSymlinksInPath().path,
                             app: app)
    }
}

// The on-disk index is an optional routing hint. A missing index or unfamiliar
// schema cannot rule out a profile. Only the provider reader returns content.
private func hasIndexedThread(_ id: String, in profile: ProfileRecord) -> Bool {
    let index = URL(fileURLWithPath: profile.home).appendingPathComponent("state_5.sqlite")
    let path = index.path
    guard (try? index.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map({
        $0.isRegularFile == true && $0.isSymbolicLink == false
    }) == true else { return false }
    var connection: OpaquePointer?
    guard sqlite3_open_v2(path, &connection, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
          let connection else { if let connection { sqlite3_close(connection) }; return false }
    defer { sqlite3_close(connection) }
    sqlite3_busy_timeout(connection, 30)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(connection, "SELECT 1 FROM threads WHERE id = ? LIMIT 1", -1, &statement, nil) == SQLITE_OK,
          let statement else { return false }
    defer { sqlite3_finalize(statement) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    guard sqlite3_bind_text(statement, 1, id, -1, transient) == SQLITE_OK else { return false }
    return sqlite3_step(statement) == SQLITE_ROW
}

private func requestThread(_ id: String, from profile: ProfileRecord, deadline: TimeInterval) throws -> [String: Any]? {
    let bundle = URL(fileURLWithPath: profile.app)
    guard Bundle(url: bundle)?.bundleIdentifier == "com.openai.codex" else { throw BridgeError.unavailable }
    guard let executable = ProviderCLI.executableURL(in: profile.app) else { throw BridgeError.unavailable }
    let process = Process()
    process.executableURL = executable
    process.arguments = ["app-server", "--stdio"]
    // Use the source Codex home without carrying target credentials or runtime
    // endpoints into the source profile's independent read-only invocation.
    process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                           "CODEX_HOME": profile.home]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let inputFD = input.fileHandleForWriting.fileDescriptor
    _ = fcntl(inputFD, F_SETNOSIGPIPE, 1)
    try process.run()
    defer {
        try? input.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let stop = ProcessInfo.processInfo.systemUptime + 0.25
            while process.isRunning && ProcessInfo.processInfo.systemUptime < stop { usleep(10_000) }
            if process.isRunning { _ = Darwin.kill(process.processIdentifier, SIGKILL) }
        }
        process.waitUntilExit()
    }
    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }
    try send(["id": 1, "method": "initialize", "params": [
        "clientInfo": ["name": "profile_deck_thread_bridge", "version": "0.1.0"],
        "capabilities": ["experimentalApi": false]
    ]])
    try send(["method": "initialized"])
    try send(["id": 2, "method": "thread/read", "params": ["threadId": id, "includeTurns": true]])
    let fd = output.fileHandleForReading.fileDescriptor
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    var buffer = Data(), chunk = [UInt8](repeating: 0, count: 32768)
    while ProcessInfo.processInfo.systemUptime < deadline {
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[..<newline]); buffer.removeSubrange(...newline)
            guard let response = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            guard (response["id"] as? Int) == 2 else { continue }
            if let error = response["error"] as? [String: Any] {
                let message = (error["message"] as? String ?? "").lowercased()
                if message.contains("thread not loaded") || message.contains("thread not found") { return nil }
                throw BridgeError.unavailable
            }
            guard let thread = (response["result"] as? [String: Any])?["thread"] as? [String: Any] else {
                throw BridgeError.unsupported
            }
            return thread
        }
        let count = Darwin.read(fd, &chunk, chunk.count)
        if count > 0 {
            buffer.append(contentsOf: chunk.prefix(count))
            guard buffer.count <= 67_108_864 else { throw BridgeError.tooLarge }
        } else if count == 0 { throw BridgeError.unavailable }
        else if errno == EAGAIN || errno == EINTR { usleep(10_000) }
        else { throw BridgeError.unavailable }
    }
    throw BridgeError.unavailable
}

private func transcript(_ thread: [String: Any], id: String, name: String) throws -> String {
    guard (thread["id"] as? String)?.lowercased() == id,
          let turns = thread["turns"] as? [[String: Any]] else { throw BridgeError.unsupported }
    var lines = ["# Local Codex thread \(id)", "Source profile: \(name)",
                 "User and assistant text only. Tool outputs, reasoning, attachments, and live state are omitted.", ""]
    for turn in turns {
        guard let items = turn["items"] as? [[String: Any]] else { continue }
        for item in items {
            switch item["type"] as? String {
            case "userMessage":
                let parts = (item["content"] as? [[String: Any]] ?? []).compactMap { content -> String? in
                    guard content["type"] as? String == "text" else { return nil }
                    return content["text"] as? String
                }
                if !parts.isEmpty { lines.append("## User\n" + parts.joined(separator: "\n")) }
            case "agentMessage":
                if let text = item["text"] as? String, !text.isEmpty {
                    let phase = item["phase"] as? String
                    lines.append("## Assistant\(phase == "commentary" ? " (progress)" : "")\n" + text)
                }
            default: break
            }
        }
    }
    guard lines.count > 4 else { throw BridgeError.unsupported }
    let result = lines.joined(separator: "\n\n")
    guard result.utf8.count <= 5_000_000 else { throw BridgeError.tooLarge }
    return result
}

private func read(link: String) throws -> String {
    let id = try threadID(link)
    let candidates = try profiles()
    guard !candidates.isEmpty else { throw BridgeError.notFound }
    let deadline = ProcessInfo.processInfo.systemUptime + 12
    let indexed = candidates.filter { ProcessInfo.processInfo.systemUptime < deadline && hasIndexedThread(id, in: $0) }
    guard indexed.count <= 1 else { throw BridgeError.ambiguous }
    let fallback = candidates.filter { $0.home != indexed.first?.home }
    var hadUnavailableReader = false
    for profile in indexed + fallback {
        let now = ProcessInfo.processInfo.systemUptime
        guard now < deadline else { throw BridgeError.unavailable }
        let allowance: TimeInterval = indexed.first?.home == profile.home ? 8 : 3
        let thread: [String: Any]?
        do { thread = try requestThread(id, from: profile, deadline: min(deadline, now + allowance)) }
        catch BridgeError.tooLarge { throw BridgeError.tooLarge }
        catch { hadUnavailableReader = true; continue }
        if let thread { return try transcript(thread, id: id, name: profile.name) }
    }
    if hadUnavailableReader { throw BridgeError.unavailable }
    throw BridgeError.notFound
}

private func respond(_ id: Any, result: [String: Any]) {
    guard var data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result]) else { return }
    data.append(10)
    FileHandle.standardOutput.write(data)
}

while let line = readLine() {
    guard let data = line.data(using: .utf8),
          let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let method = message["method"] as? String,
          let id = message["id"] else { continue }
    switch method {
    case "initialize":
        respond(id, result: ["protocolVersion": "2025-06-18", "capabilities": ["tools": [:]],
                             "serverInfo": ["name": "profile-deck-local-threads", "version": "0.2.0"]])
    case "tools/list":
        respond(id, result: ["tools": [[
            "name": "read_local_thread",
            "description": "Use when the user pastes a codex://threads/... link to reference another task, including when the current profile cannot find it. Reads user and assistant text from enabled local Profile Deck instances. Follow the returned next offset for long threads.",
            "annotations": ["readOnlyHint": true, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false],
            "inputSchema": ["type": "object", "properties": [
                "url": ["type": "string", "description": "codex://threads/<thread-id> link"],
                "offset": ["type": "integer", "minimum": 0, "description": "Character offset, default 0"],
                "limit": ["type": "integer", "minimum": 1, "maximum": 80000, "description": "Maximum characters returned, default 80000"]
            ], "required": ["url"]]
        ]]])
    case "tools/call":
        let params = message["params"] as? [String: Any] ?? [:]
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        let url = arguments["url"] as? String ?? ""
        do {
            guard params["name"] as? String == "read_local_thread" else { throw BridgeError.unsupported }
            let offset = arguments["offset"] as? Int ?? 0
            let limit = arguments["limit"] as? Int ?? 80000
            guard offset >= 0, (1...80000).contains(limit) else { throw BridgeError.invalidRange }
            let full = try read(link: url)
            guard offset <= full.count else { throw BridgeError.invalidRange }
            let excerpt = String(full.dropFirst(offset).prefix(limit))
            let next = offset + excerpt.count
            let header = "Transcript characters: \(full.count). Offset: \(offset). Next offset: \(next < full.count ? String(next) : "none").\n\n"
            respond(id, result: ["content": [["type": "text", "text": header + excerpt]]])
        } catch {
            respond(id, result: ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]])
        }
    default:
        respond(id, result: [:])
    }
}
