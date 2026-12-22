import Foundation
import CryptoKit
import SQLite3
import Darwin

/// Native project RPC values and a consistent read-only catalogue snapshot.
enum PortableProjectCatalogue {
    static func list(_ rpc: ProviderRPC) async throws -> [PortableProject] {
        var projects: [PortableProject] = []
        var cursor: String?
        var seen = Set<String>()
        repeat {
            var params: [String: JSONValue] = ["sortKey": .string("position"), "sortDirection": .string("asc"), "limit": .number(100)]
            if let cursor { params["cursor"] = .string(cursor) }
            let response = try await rpc.call(method: "project/list", params: .object(params))
            guard let data = response["data"].array else { throw PortableProjectSyncError.invalidCatalogue }
            projects += try data.map(decode)
            guard projects.count <= 10_000 else { throw PortableProjectSyncError.invalidCatalogue }
            cursor = response["nextCursor"].string
            if let cursor, !seen.insert(cursor).inserted { throw PortableProjectSyncError.invalidCatalogue }
        } while cursor != nil
        guard Set(projects.map(\.id)).count == projects.count else { throw PortableProjectSyncError.invalidCatalogue }
        return projects
    }

    static func decode(_ value: JSONValue) throws -> PortableProject {
        guard let id = value["id"].string, validName(id),
              let name = value["name"].string, validName(name),
              let roots = decodeRoots(value["roots"]),
              let metadata = value["metadata"].object,
              metadata.values.allSatisfy({ $0.string != nil }) else { throw PortableProjectSyncError.invalidCatalogue }
        return PortableProject(id: id, name: name, roots: roots, metadata: metadata.compactMapValues(\.string))
    }

    static func validAppearance(key: String, value: String) -> Bool {
        switch key {
        case "appearance.color":
            return value.utf8.count <= 32 && !value.isEmpty && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 35 || $0 == 45
            }
        case "appearance.marker":
            guard value.utf8.count <= 128,
                  let marker = try? JSONDecoder().decode([String: String].self, from: Data(value.utf8)),
                  Set(marker.keys) == ["kind", "icon"], marker["kind"] == "icon", let icon = marker["icon"],
                  !icon.isEmpty, icon.utf8.count <= 64 else { return false }
            return icon.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 || $0 == 95
            }
        default: return false
        }
    }

    static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 4096 && !value.contains("\0")
    }

    static func normalizedRoot(_ value: String) -> String? {
        guard value.hasPrefix("/"), value.utf8.count <= 16_384, !value.contains("\0") else { return nil }
        let normalized = URL(fileURLWithPath: value).standardizedFileURL.path
        return normalized == "/" ? "/" : normalized
    }

    private static func decodeRoots(_ value: JSONValue) -> [String]? {
        guard let values = value.array, values.count <= 1000 else { return nil }
        let paths = values.compactMap { root -> String? in
            guard root.object?.keys.count == 1, let path = root["path"].string else { return nil }
            return normalizedRoot(path)
        }
        return paths.count == values.count && Set(paths).count == paths.count ? paths : nil
    }

    static func rootsValue(_ roots: [String]) -> JSONValue {
        .array(roots.map { .object(["path": .string($0)]) })
    }

    static func metadataValue(_ metadata: [String: String]) -> JSONValue {
        .object(metadata.mapValues(JSONValue.string))
    }

    static func validRequest(method: String, params: JSONValue) -> Bool {
        guard let values = params.object else { return false }
        switch method {
        case "project/list":
            return Set(values.keys).isSubset(of: ["cursor", "limit", "sortKey", "sortDirection"]) &&
                params["sortKey"].string == "position" && params["sortDirection"].string == "asc" &&
                params["limit"].int == 100 && (values["cursor"] == nil || params["cursor"].string != nil)
        case "project/read": return Set(values.keys) == ["projectId"] && params["projectId"].string.map(validName) == true
        case "project/create", "project/update":
            let idKey = method == "project/create" ? "idempotencyKey" : "projectId"
            guard Set(values.keys) == [idKey, "name", "roots", "metadata"],
                  params[idKey].string.map(validName) == true,
                  params["name"].string.map(validName) == true,
                  decodeRoots(params["roots"]) != nil,
                  let metadata = params["metadata"].object, metadata.values.allSatisfy({ $0.string != nil }) else { return false }
            if method == "project/create" {
                return metadata.allSatisfy { key, value in validAppearance(key: key, value: value.string ?? "") }
            }
            return true
        case "project/move":
            return Set(values.keys) == ["projectId", "beforeProjectId"] &&
                params["projectId"].string.map(validName) == true &&
                (params["beforeProjectId"] == .null || params["beforeProjectId"].string.map(validName) == true)
        default: return false
        }
    }

    static func sourceFingerprint(home: String) -> String? {
        guard let projects = try? readOpenCatalogue(home: home) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(projects) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Read-only SQLite snapshot of the installed provider's known project catalogue.
    /// SQLite's read transaction includes committed WAL data and excludes concurrent partial updates.
    static func readOpenCatalogue(home: String) throws -> [PortableProject] {
        let file = URL(fileURLWithPath: home).appendingPathComponent("state_5.sqlite")
        guard let resources = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              resources.isRegularFile == true, resources.isSymbolicLink == false,
              let physicalHome = realpath(home, nil) else {
            throw PortableProjectSyncError.sourceUnavailable
        }
        defer { free(physicalHome) }
        // Foundation abbreviates /private/var on macOS; SQLite NOFOLLOW
        // needs the physical path with no symbolic link components.
        let physicalFile = String(cString: physicalHome) + "/state_5.sqlite"
        var database: OpaquePointer?
        let opened = sqlite3_open_v2(physicalFile, &database, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOFOLLOW, nil)
        defer { sqlite3_close(database) }
        guard opened == SQLITE_OK, let database else { throw PortableProjectSyncError.sourceUnavailable }
        sqlite3_busy_timeout(database, 1000)
        guard sqlite3_exec(database, "PRAGMA query_only=ON; BEGIN", nil, nil, nil) == SQLITE_OK else {
            throw PortableProjectSyncError.sourceUnavailable
        }
        defer { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
        func checkSchema(_ sql: String, expected: [String: String]) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
                throw PortableProjectSyncError.invalidCatalogue
            }
            defer { sqlite3_finalize(statement) }
            var actual: [String: String] = [:]
            var step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                if let name = sqlite3_column_text(statement, 1), let type = sqlite3_column_text(statement, 2) {
                    actual[String(cString: name)] = String(cString: type).uppercased()
                }
                step = sqlite3_step(statement)
            }
            guard step == SQLITE_DONE, expected.allSatisfy({ actual[$0.key] == $0.value }) else {
                throw PortableProjectSyncError.invalidCatalogue
            }
        }
        try checkSchema("PRAGMA table_info(projects)", expected: ["id": "TEXT", "name": "TEXT", "metadata": "TEXT", "position": "INTEGER"])
        try checkSchema("PRAGMA table_info(project_roots)", expected: ["project_id": "TEXT", "position": "INTEGER", "path": "TEXT"])
        let sql = """
            SELECT p.id, p.name,
              CASE WHEN json_valid(p.metadata) THEN json_extract(p.metadata, '$."appearance.color"') END,
              CASE WHEN json_valid(p.metadata) THEN json_extract(p.metadata, '$."appearance.marker"') END,
              r.path, p.position, r.position
            FROM projects p LEFT JOIN project_roots r ON p.id = r.project_id
            ORDER BY p.position ASC, p.id ASC, r.position ASC
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw PortableProjectSyncError.invalidCatalogue
        }
        defer { sqlite3_finalize(statement) }
        func text(_ index: Int32) -> String? {
            guard sqlite3_column_type(statement, index) == SQLITE_TEXT,
                  let value = sqlite3_column_text(statement, index), sqlite3_column_bytes(statement, index) <= 16_384 else { return nil }
            return String(bytes: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index))), encoding: .utf8)
        }
        var projects: [PortableProject] = []
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            guard let id = text(0), validName(id), let name = text(1), validName(name),
                  sqlite3_column_type(statement, 5) == SQLITE_INTEGER else { throw PortableProjectSyncError.invalidCatalogue }
            if projects.last?.id != id {
                var metadata: [String: String] = [:]
                for (column, key) in [(Int32(2), "appearance.color"), (Int32(3), "appearance.marker")] {
                    if let value = text(column), validAppearance(key: key, value: value) { metadata[key] = value }
                }
                projects.append(PortableProject(id: id, name: name, roots: [], metadata: metadata))
            }
            if sqlite3_column_type(statement, 4) != SQLITE_NULL {
                guard let raw = text(4), let path = normalizedRoot(raw), sqlite3_column_type(statement, 6) == SQLITE_INTEGER,
                      !projects[projects.count - 1].roots.contains(path), projects[projects.count - 1].roots.count < 1000 else {
                    throw PortableProjectSyncError.invalidCatalogue
                }
                projects[projects.count - 1].roots.append(path)
            }
            guard projects.count <= 10_000 else { throw PortableProjectSyncError.invalidCatalogue }
            step = sqlite3_step(statement)
        }
        guard step == SQLITE_DONE, Set(projects.map(\.id)).count == projects.count else { throw PortableProjectSyncError.invalidCatalogue }
        return projects
    }
}
