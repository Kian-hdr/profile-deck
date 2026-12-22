import Foundation
import CryptoKit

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
                projects = try await PortableProjectCatalogue.list(reader).map { project in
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
                try PortableProjectCatalogue.readOpenCatalogue(home: source.canonicalHome)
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
        let target = try await PortableProjectCatalogue.list(writer)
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
                    "name": .string(incoming.name), "roots": PortableProjectCatalogue.rootsValue(incoming.roots),
                    "metadata": PortableProjectCatalogue.metadataValue(incoming.appearance)
                ]))
                existing = try PortableProjectCatalogue.decode(response["project"])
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
                    "roots": PortableProjectCatalogue.rootsValue(desired.roots), "metadata": PortableProjectCatalogue.metadataValue(desired.metadata)
                ]))
                guard try PortableProjectCatalogue.decode(response["project"]) == desired else { throw PortableProjectSyncError.verificationFailed }
                result.updated += 1
            } else if target.contains(where: { $0.id == existing.id }) {
                result.unchanged += 1
            }
            selected.append(existing.id)
            expected[existing.id] = desired
        }

        let afterUpdate = try await PortableProjectCatalogue.list(writer)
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
        let verified = try await PortableProjectCatalogue.list(writer)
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

    nonisolated static func validAppearance(key: String, value: String) -> Bool {
        PortableProjectCatalogue.validAppearance(key: key, value: value)
    }

    nonisolated static func validName(_ value: String) -> Bool {
        PortableProjectCatalogue.validName(value)
    }

    nonisolated static func normalizedRoot(_ value: String) -> String? {
        PortableProjectCatalogue.normalizedRoot(value)
    }

    nonisolated static func validRequest(method: String, params: JSONValue) -> Bool {
        PortableProjectCatalogue.validRequest(method: method, params: params)
    }

    nonisolated static func sourceFingerprint(home: String) -> String? {
        PortableProjectCatalogue.sourceFingerprint(home: home)
    }

    nonisolated static func readOpenCatalogue(home: String) throws -> [PortableProject] {
        try PortableProjectCatalogue.readOpenCatalogue(home: home)
    }
}
