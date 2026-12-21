import Foundation
import CryptoKit
import SQLite3
import Darwin

struct PortableProjectSyncResult: Sendable, Equatable {
    var created = 0
    var updated = 0
    var moved = 0
    var unchanged = 0
    var conflicts = 0
    var sourceCount = 0
    var sourceRead = ""
}

enum PortableProjectSyncError: LocalizedError {
    case sourceUnavailable, targetBusy, invalidCatalogue, verificationFailed, syncing

    var errorDescription: String? {
        switch self {
        case .sourceUnavailable: "The registered shared project source is unavailable."
        case .targetBusy: "Close the target profile before synchronizing projects."
        case .invalidCatalogue: "The project catalogue has an unsupported format."
        case .verificationFailed: "The native project catalogue did not verify after synchronization."
        case .syncing: "Another project synchronization is in progress."
        }
    }
}

struct PortableProject: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var roots: [String]
    var metadata: [String: String] = [:]

    var rootSet: [String] { roots.sorted() }
    var appearance: [String: String] {
        metadata.filter { PortableProjectSync.validAppearance(key: $0.key, value: $0.value) }
    }

    func applying(_ source: PortableProject) -> PortableProject {
        var result = self
        result.name = source.name
        result.roots = source.roots
        result.metadata.merge(source.appearance) { _, incoming in incoming }
        return result
    }
}

/// Synchronizes local project definitions between isolated, registered profiles.
actor PortableProjectSync {
    private var syncing = false

    func reconcile(profile: Profile, world: SharedWorld, profiles: [Profile]) async throws -> PortableProjectSyncResult {
        guard !syncing else { throw PortableProjectSyncError.syncing }
        syncing = true
        defer { syncing = false }
        let sourceHome = NativeAdapter.canonical(world.sourceHome)
        guard profile.automaticallySharesResources else { return PortableProjectSyncResult() }
        guard sourceHome != profile.canonicalHome else { return PortableProjectSyncResult() }
        guard let source = profiles.first(where: { $0.canonicalHome == sourceHome }),
              profiles.filter({ $0.canonicalHome == sourceHome }).count == 1,
              profiles.filter({ $0.canonicalHome == profile.canonicalHome && $0.id == profile.id }).count == 1,
              profiles.filter({ $0.canonicalHome == profile.canonicalHome }).count == 1 else {
            throw PortableProjectSyncError.sourceUnavailable
        }
        guard Self.targetIsEligible(state: await NativeAdapter().inspect(profile: profile).state) else {
            throw PortableProjectSyncError.targetBusy
        }
        try NativeAdapter.validatePaths(source)
        try NativeAdapter.validatePaths(profile)
        let sourceState = await NativeAdapter().inspect(profile: source).state
        let projects: [PortableProject]
        let sourceRead: String
        if sourceState == .closed {
            let reader = ProviderRPC(profile: source, purpose: .projectRead)
            do {
                projects = try await Self.list(reader).map { project in
                    var portable = project
                    portable.metadata = project.appearance
                    return portable
                }
                await reader.close()
                sourceRead = "Native project catalogue"
            } catch {
                await reader.close()
                throw error
            }
        } else if sourceState == .open {
            try await NativeAdapter.validateClient(profile: source)
            projects = try await Task.detached(priority: .utility) {
                try Self.readOpenCatalogue(home: source.canonicalHome)
            }.value
            sourceRead = "Read-only native project catalogue"
        } else {
            throw PortableProjectSyncError.sourceUnavailable
        }

        let writer = ProviderRPC(profile: profile, purpose: .projectConfiguration)
        do {
            let result = try await Self.apply(source: projects, sourceID: source.id, targetID: profile.id,
                                              sourceRead: sourceRead, writer: writer)
            await writer.close()
            return result
        } catch {
            await writer.close()
            throw error
        }
    }

    private static func apply(source: [PortableProject], sourceID: UUID, targetID: UUID,
                              sourceRead: String, writer: ProviderRPC) async throws -> PortableProjectSyncResult {
        var result = PortableProjectSyncResult(sourceCount: source.count, sourceRead: sourceRead)
        let target = try await list(writer)
        var selected: [String] = []
        var expected: [String: PortableProject] = [:]
        for incoming in source {
            let match = match(incoming, source: source, target: target)
            var existing: PortableProject
            switch match {
            case .conflict:
                result.conflicts += 1
                continue
            case .existing(let project):
                existing = project
            case .create:
                let response = try await writer.call(method: "project/create", params: .object([
                    "idempotencyKey": .string(idempotencyKey(sourceID: sourceID, targetID: targetID, projectID: incoming.id)),
                    "name": .string(incoming.name), "roots": rootsValue(incoming.roots),
                    "metadata": metadataValue(incoming.appearance)
                ]))
                existing = try decode(response["project"])
                // The provider returns the original project for a reused key. A
                // prior synchronization may have established it with older roots.
                if target.contains(where: { $0.id == existing.id }) {
                    guard !selected.contains(existing.id) else { throw PortableProjectSyncError.verificationFailed }
                } else {
                    guard existing.rootSet == incoming.rootSet else { throw PortableProjectSyncError.verificationFailed }
                    result.created += 1
                }
            }
            guard !selected.contains(existing.id) else { throw PortableProjectSyncError.verificationFailed }
            let desired = existing.applying(incoming)
            if desired != existing {
                let response = try await writer.call(method: "project/update", params: .object([
                    "projectId": .string(existing.id), "name": .string(desired.name),
                    "roots": rootsValue(desired.roots), "metadata": metadataValue(desired.metadata)
                ]))
                guard try decode(response["project"]) == desired else { throw PortableProjectSyncError.verificationFailed }
                result.updated += 1
            } else if target.contains(where: { $0.id == existing.id }) {
                result.unchanged += 1
            }
            selected.append(existing.id)
            expected[existing.id] = desired
        }

        let afterUpdate = try await list(writer)
        let original = afterUpdate.map(\.id)
        var current = original
        let desired = desiredOrder(current: current, selected: selected)
        let selectedSet = Set(selected)
        for (index, id) in desired.enumerated().reversed() where selectedSet.contains(id) {
            let next = index + 1 == desired.count ? nil : desired[index + 1]
            guard let position = current.firstIndex(of: id) else { throw PortableProjectSyncError.verificationFailed }
            let alreadyNext = position + 1 < current.count ? current[position + 1] : nil
            guard alreadyNext != next else { continue }
            _ = try await writer.call(method: "project/move", params: .object([
                "projectId": .string(id), "beforeProjectId": next.map(JSONValue.string) ?? .null
            ]))
            current.remove(at: position)
            let insertion = next.flatMap { current.firstIndex(of: $0) } ?? current.count
            current.insert(id, at: insertion)
            result.moved += 1
        }
        let verified = try await list(writer)
        guard verified.map(\.id) == desired,
              verified.filter({ expected[$0.id] != nil }).allSatisfy({ expected[$0.id] == $0 }),
              target.filter({ !selectedSet.contains($0.id) }).allSatisfy({ verified.contains($0) }) else {
            throw PortableProjectSyncError.verificationFailed
        }
        return result
    }

    enum Match: Equatable {
        case existing(PortableProject), create, conflict
    }

    nonisolated static func match(_ incoming: PortableProject, source: [PortableProject], target: [PortableProject]) -> Match {
        let candidates = target.filter { $0.rootSet == incoming.rootSet }
        let sameRoots = source.filter { $0.rootSet == incoming.rootSet }
        let exact = candidates.filter { $0.name == incoming.name }
        let sameName = sameRoots.filter { $0.name == incoming.name }
        guard sameName.count == 1 else { return .conflict }
        if exact.count == 1 { return .existing(exact[0]) }
        guard exact.isEmpty else { return .conflict }
        if incoming.roots.isEmpty {
            return candidates.isEmpty || !target.contains(where: { $0.name == incoming.name }) ? .create : .conflict
        }
        if sameRoots.count == 1, candidates.count == 1 { return .existing(candidates[0]) }
        // An exact name plus overlapping roots is sufficient to recognize a
        // folder added to or removed from an otherwise matching project.
        if candidates.isEmpty {
            let incomingPaths = Set(incoming.roots)
            let overlapping = target.filter {
                $0.name == incoming.name && !incomingPaths.isDisjoint(with: $0.roots)
            }
            let sourceNames = source.filter { $0.name == incoming.name }
            if overlapping.count == 1, sourceNames.count == 1 { return .existing(overlapping[0]) }
            if !overlapping.isEmpty { return .conflict }
        }
        let reservedNames = Set(sameRoots.filter { $0.id != incoming.id }.map(\.name))
        if candidates.isEmpty || candidates.allSatisfy({ reservedNames.contains($0.name) }) {
            return .create
        }
        return .conflict
    }

    nonisolated static func targetIsEligible(state: ProcessState) -> Bool { state == .closed }

    nonisolated static func desiredOrder(current: [String], selected: [String]) -> [String] {
        let selectedSet = Set(selected)
        var sequence = selected.makeIterator()
        return current.map { id in selectedSet.contains(id) ? (sequence.next() ?? id) : id }
    }

    nonisolated static func idempotencyKey(sourceID: UUID, targetID: UUID, projectID: String) -> String {
        let seed = "\(sourceID.uuidString)|\(targetID.uuidString)|\(projectID)"
        return "profile-deck-" + SHA256.hash(data: Data(seed.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func list(_ rpc: ProviderRPC) async throws -> [PortableProject] {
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

    private static func decode(_ value: JSONValue) throws -> PortableProject {
        guard let id = value["id"].string, validName(id),
              let name = value["name"].string, validName(name),
              let roots = decodeRoots(value["roots"]),
              let metadata = value["metadata"].object,
              metadata.values.allSatisfy({ $0.string != nil }) else { throw PortableProjectSyncError.invalidCatalogue }
        return PortableProject(id: id, name: name, roots: roots, metadata: metadata.compactMapValues(\.string))
    }

    nonisolated static func validAppearance(key: String, value: String) -> Bool {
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

    nonisolated static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value.utf8.count <= 4096 && !value.contains("\0")
    }

    nonisolated static func normalizedRoot(_ value: String) -> String? {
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

    private static func rootsValue(_ roots: [String]) -> JSONValue {
        .array(roots.map { .object(["path": .string($0)]) })
    }

    private static func metadataValue(_ metadata: [String: String]) -> JSONValue {
        .object(metadata.mapValues(JSONValue.string))
    }

    nonisolated static func validRequest(method: String, params: JSONValue) -> Bool {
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

    nonisolated static func sourceFingerprint(home: String) -> String? {
        guard let projects = try? readOpenCatalogue(home: home) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(projects) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Read-only SQLite snapshot of the installed provider's known project catalogue.
    /// SQLite's read transaction includes committed WAL data and excludes concurrent partial updates.
    nonisolated static func readOpenCatalogue(home: String) throws -> [PortableProject] {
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
