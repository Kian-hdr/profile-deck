import AppKit
import Foundation
import SQLite3

struct ProfileRecord: Sendable {
    let id: UUID?
    let name: String
    let home: String
    let data: String?
    let app: String
}

let registryPath = ProcessInfo.processInfo.environment["PROFILE_DECK_DATABASE"] ??
        (NSHomeDirectory() + "/Library/Application Support/Profile Deck/deck.sqlite")

func registryDocument() throws -> [String: Any] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(registryPath, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
          let db else { if let db { sqlite3_close(db) }; throw BridgeError.unavailable }
    defer { sqlite3_close(db) }
    sqlite3_busy_timeout(db, 75)
    sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8_388_608)
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT payload FROM deck_state WHERE id=1 AND schema_version=1", -1, &statement, nil) == SQLITE_OK else { throw BridgeError.unavailable }
    defer { sqlite3_finalize(statement) }
    guard sqlite3_step(statement) == SQLITE_ROW,
          let bytes = sqlite3_column_blob(statement, 0),
          let document = try JSONSerialization.jsonObject(with: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))) as? [String: Any] else { throw BridgeError.unavailable }
    return document
}

func profiles() throws -> [ProfileRecord] { try profileRecords(in: registryDocument()) }

func profileRecords(in document: [String: Any]) throws -> [ProfileRecord] {
    guard let rows = document["profiles"] as? [[String: Any]] else { throw BridgeError.unavailable }
    return rows.compactMap { row in
        guard row["localThreadLinksEnabled"] as? Bool != false,
              let name = row["name"] as? String, let home = row["homePath"] as? String,
              let app = row["appPath"] as? String, home.hasPrefix("/"), app.hasPrefix("/") else { return nil }
        let id = (row["id"] as? String).flatMap(UUID.init(uuidString:))
        let data = (row["dataPath"] as? String).flatMap { $0.hasPrefix("/") ? ProfileProcessInspection.canonical($0) : nil }
        return ProfileRecord(id: id, name: name, home: ProfileProcessInspection.canonical(home), data: data, app: app)
    }
}

func registeredCaller(in candidates: [ProfileRecord]) throws -> ProfileRecord {
    guard let home = ProcessInfo.processInfo.environment["CODEX_HOME"], home.hasPrefix("/") else {
        throw BridgeError.unregisteredCaller
    }
    let canonicalHome = ProfileProcessInspection.canonical(home)
    let matches = candidates.filter { $0.id != nil && $0.home == canonicalHome }
    guard matches.count == 1, let caller = matches.first else { throw BridgeError.unregisteredCaller }
    return caller
}

func targetProfile(_ raw: Any?, in candidates: [ProfileRecord]) throws -> ProfileRecord {
    guard let raw = raw as? String, let id = UUID(uuidString: raw) else { throw BridgeError.unknownProfile }
    let matches = candidates.filter { $0.id == id }
    guard matches.count == 1, let match = matches.first else { throw BridgeError.unknownProfile }
    return match
}

@MainActor func instanceList() throws -> [String: Any] {
    let candidates = try profiles()
    let caller = try registeredCaller(in: candidates)
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").filter { !$0.isTerminated }
    let identities = apps.compactMap { ProfileProcessInspection.readIdentity(pid: $0.processIdentifier) }
    let namedClients = URL(fileURLWithPath: registryPath).deletingLastPathComponent().appendingPathComponent("Named Clients")
    let records: [[String: Any]] = candidates.compactMap { profile in
        guard let id = profile.id else { return nil }
        var state = "unverified"
        if let data = profile.data, let bundle = Bundle(path: profile.app), bundle.bundleIdentifier == "com.openai.codex",
           let executable = bundle.executableURL {
            let original = ProfileProcessInspection.canonical(executable.path)
            let copies = ProfileProcessInspection.canonical(namedClients.appendingPathComponent(id.uuidString.lowercased()).path)
            let matches = identities.filter { identity in
                guard identity.home == profile.home, identity.data == data else { return false }
                if identity.executable == original { return true }
                let path = URL(fileURLWithPath: identity.executable)
                let candidate = path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                return path.lastPathComponent == executable.lastPathComponent && candidate.pathExtension == "app" &&
                    candidate.deletingLastPathComponent().deletingLastPathComponent().path == copies
            }
            if matches.count == 1 { state = "running" }
            else if matches.isEmpty && identities.count == apps.count { state = "not_observed" }
        }
        return ["profileId": id.uuidString.lowercased(), "name": profile.name,
                "isCurrentProfile": id == caller.id, "nativeClient": state]
    }
    return ["instances": records]
}
