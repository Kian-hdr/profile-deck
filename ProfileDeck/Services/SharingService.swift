import Foundation
import Darwin

/// All providers are injected in tests; fixture operations never touch an installed profile.
actor SharingService {
    typealias RuntimeCheck = @Sendable (Profile) async -> RuntimeSnapshot
    typealias RPCCall = @Sendable (Profile, String, JSONValue) async throws -> JSONValue
    private let runtime: RuntimeCheck
    private let rpc: RPCCall
    private let readOpenSource: @Sendable (Profile) async throws -> [String: JSONValue]
    private let recoveryStore: SharingRecoveryStore
    private let files = FileManager.default
    // Executable plugin caches belong to each provider home. Shared symlinks
    // escape the native client's canonical trusted-code roots.
    private static let names = ["skills", "AGENTS.md", "rules", "pets", "memories", "keybindings.json"]
    static let qualifiedRetainedPreferenceBuilds = PortablePreferencePolicy.qualifiedRetainedPreferenceBuilds
    static let preferenceAllowlist: Set<String> = ["model", "model_reasoning_effort", "model_verbosity", "model_reasoning_summary", "personality", "service_tier", "instructions", "developer_instructions"]

    init(recoveryRoot: URL? = nil,
         runtime: @escaping RuntimeCheck = { await NativeAdapter().snapshot(profile: $0) },
         readOpenSource: @escaping @Sendable (Profile) async throws -> [String: JSONValue] = { profile in
             let authorization = MCPAuthorizationService(profile: profile)
             do {
                 let values = try await authorization.configurationValues()
                 await authorization.close()
                 return values
             } catch {
                 await authorization.close()
                 throw error
             }
         },
         rpc: @escaping RPCCall = { profile, method, params in
             let client = ProviderRPC(profile: profile)
             do { let result = try await client.call(method: method, params: params); await client.close(); return result }
             catch { await client.close(); throw error }
         }) {
        self.recoveryStore = SharingRecoveryStore(recoveryRoot: recoveryRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Profile Deck/Recovery", isDirectory: true))
        self.runtime = runtime
        self.rpc = rpc
        self.readOpenSource = readOpenSource
    }

    /// Bootstrap shared paths before any provider helper can create default skills.
    /// Only manager-owned, closed profiles qualify; independent content is preserved.
    func prepareNewProfileSources(profile: Profile, world: SharedWorld) async throws -> ConfigurationTransaction? {
        guard profile.createdByDeck, profile.automaticallySharesResources else { return nil }
        let marker = URL(fileURLWithPath: profile.homePath).appendingPathComponent(".profile-deck-owner")
        guard (try? String(contentsOf: marker, encoding: .utf8)) == profile.id.uuidString else {
            throw DeckError.message("The profile folder is not owned by Profile Deck. Adopt it explicitly.")
        }
        let worldLock = try acquireWorldLock(world)
        defer { flock(worldLock, LOCK_UN); Darwin.close(worldLock) }
        let profileLock = try ProfileOperationLock(home: profile.canonicalHome)
        defer { withExtendedLifetime(profileLock) {} }
        guard await runtime(profile).state == .closed else { throw ProviderRPCError.busy }
        try Self.validatePluginRuntimeLocation(profile)
        let inspection = await inspect(profile: profile, world: world)
        let conflicts = inspection.resources.filter { $0.state == .conflict }
        guard conflicts.isEmpty else {
            throw DeckError.message("Independent shared paths need review: " + conflicts.map(\.name).joined(separator: ", ") + ". Existing files were preserved.")
        }
        // A secondary profile may link shared memories only after its provider
        // configuration confirms that it cannot generate into the shared folder.
        let pending = inspection.resources.filter {
            Self.names.contains($0.id) && $0.id != "memories" && $0.state == .pending
        }
        guard !pending.isEmpty else { return nil }
        for resource in pending { try Self.validateLinkTarget(profile: profile, path: resource.targetPath) }
        var record = RecoveryRecord(profile: profile, kind: "configuration", worldSourcePath: world.sourceHome)
        var transaction = try recoveryStore.saveRecovery(record, title: "Prepare new profile shared sources")
        do {
            for resource in pending {
                guard await runtime(profile).state == .closed else { throw ProviderRPCError.busy }
                try Self.validateLinkTarget(profile: profile, path: resource.targetPath)
                guard !Self.pathExists(URL(fileURLWithPath: resource.targetPath)) else {
                    throw DeckError.message("A shared path changed during setup. Existing files were preserved.")
                }
                try files.createDirectory(at: URL(fileURLWithPath: resource.targetPath).deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createSymbolicLink(atPath: resource.targetPath, withDestinationPath: resource.sourcePath)
                record.links.append(LinkRecovery(target: resource.targetPath, source: resource.sourcePath))
                try recoveryStore.updateRecovery(record, transaction: transaction)
            }
            transaction.state = .applied
            transaction.detail = "Shared sources prepared before provider initialization. Configuration verification is still required before launch."
        } catch {
            transaction.state = .failed
            transaction.detail = "Shared source setup stopped: \(error.localizedDescription) Recovery is available."
        }
        transaction.safeToLaunch = false
        return transaction
    }

    func inspect(profile: Profile, world: SharedWorld) async -> SharedInspection {
        var resources = Self.names.map { name -> SharedResource in
            let source = URL(fileURLWithPath: world.sourceHome).appendingPathComponent(name)
            let target = URL(fileURLWithPath: profile.homePath).appendingPathComponent(name)
            let sourceExists = files.fileExists(atPath: source.path)
            let same = sourceExists && source.resolvingSymlinksInPath().path == target.resolvingSymlinksInPath().path
            let targetExists = Self.pathExists(target)
            return SharedResource(id: name, name: name, sourcePath: source.path, targetPath: target.path,
                state: !sourceExists ? .unavailable : same ? .shared : targetExists ? .conflict : .pending,
                detail: !sourceExists ? "Canonical source is missing. No empty replacement will be created." : same ? "Same source on disk. Existing tasks may retain previously loaded content." : targetExists ? "An independent path exists. Review it before changing ownership." : "Can link when this profile is closed.")
        }
        let override = URL(fileURLWithPath: profile.homePath).appendingPathComponent("AGENTS.override.md")
        if Self.pathExists(override) {
            resources.append(SharedResource(id: "instruction-override", name: "Instruction override", sourcePath: world.sourceHome, targetPath: override.path, state: .conflict, detail: "This file can override the shared global instructions. Review it in the native client."))
        }
        for path in world.workspacePaths {
            resources.append(SharedResource(id: "workspace:" + path, name: URL(fileURLWithPath: path).lastPathComponent, sourcePath: path, targetPath: path, state: files.fileExists(atPath: path) ? .shared : .unavailable, detail: "Shared folder reference. Availability does not prove registration in the native client or conflict-free editing."))
        }
        resources.append(SharedResource(id: "effective-config", name: "Custom instructions and preferences", sourcePath: world.sourceHome, targetPath: profile.homePath, state: .unchecked, detail: "Use Apply to compare approved configuration through the provider while source and target are closed. Disk sharing does not prove a task loaded these settings."))
        return SharedInspection(profileID: profile.id, resources: resources)
    }

    struct ConfigurationPreview: Sendable {
        var resources: [SharedResource]
        var token: String?
        var detail: String
    }

    func preview(profile: Profile, world: SharedWorld, allProfiles: [Profile]) async throws -> ConfigurationPreview {
        let inspection = await inspect(profile: profile, world: world)
        var resources = inspection.resources.filter { $0.id != "effective-config" }
        guard let sourceProfile = allProfiles.first(where: { $0.canonicalHome == URL(fileURLWithPath: world.sourceHome).resolvingSymlinksInPath().path }) else { throw DeckError.message("Register the canonical source profile before reviewing configuration.") }
        guard await runtime(profile).state == .closed, await runtime(sourceProfile).state == .closed else {
            return ConfigurationPreview(resources: resources, token: nil, detail: "Exact before/after configuration review is unavailable while either instance is open. Close source and target, then refresh this preview. No configuration was changed.")
        }
        let source = try await readConfiguration(sourceProfile)
        let target = profile.canonicalHome == sourceProfile.canonicalHome ? source : try await readConfiguration(profile)
        let plan = try SharingConfigurationPlanner.prepare(profile: profile, world: world, sourceProfile: sourceProfile, source: source, target: target, previousLedger: recoveryStore.readLedger(profile: profile))
        resources += plan.resources
        let conflicts = inspection.resources.contains { $0.state == .conflict }
        return ConfigurationPreview(resources: resources,
            token: conflicts ? nil : try SharingConfigurationPlanner.previewToken(profile: profile, world: world, source: source, target: target, inspection: inspection, plan: plan),
            detail: conflicts ? "Resolve conflicting shared paths before applying configuration." : "Review the exact approved values below. A change to source, target, sharing policy or managed ownership invalidates this review. Externally changed MCP definitions are preserved.")
    }

    func apply(profile: Profile, world: SharedWorld, allProfiles: [Profile], expectedPreviewToken: String? = nil, capabilitiesOnly: Bool = false) async throws -> ConfigurationTransaction {
        let snapshot = await runtime(profile)
        guard snapshot.state == .closed else { return pending(profile, "Close this profile before applying shared configuration.") }
        try Self.validatePluginRuntimeLocation(profile)
        guard let sourceProfile = allProfiles.first(where: { $0.canonicalHome == URL(fileURLWithPath: world.sourceHome).resolvingSymlinksInPath().path }) else {
            throw DeckError.message("Register the canonical source profile before applying shared preferences.")
        }
        guard world.memoryOwnerID == nil || world.memoryOwnerID == sourceProfile.id else { throw DeckError.message("The memory owner differs from the canonical source. Complete a validated ownership handover before applying changes.") }
        let worldLock = try acquireWorldLock(world)
        defer { flock(worldLock, LOCK_UN); Darwin.close(worldLock) }
        let sourceClosed = await runtime(sourceProfile).state == .closed
        let inspection = await inspect(profile: profile, world: world)
        guard capabilitiesOnly || !inspection.resources.contains(where: { $0.state == .conflict }) else { throw DeckError.message("Resolve independent shared paths or instruction overrides first. No files were replaced.") }
        let source: ConfigurationSnapshot?
        if sourceClosed {
            source = try await readConfiguration(sourceProfile)
        } else if capabilitiesOnly && expectedPreviewToken == nil {
            source = try await ConfigurationSnapshot(values: readOpenSource(sourceProfile), version: "")
        } else {
            source = nil
        }
        try Task.checkCancellation()
        let target = try await readConfiguration(profile)
        var plan = try SharingConfigurationPlanner.prepare(profile: profile, world: world, sourceProfile: sourceProfile, source: source, target: target, previousLedger: recoveryStore.readLedger(profile: profile), capabilitiesOnly: capabilitiesOnly)
        if let expectedPreviewToken {
            guard let source else { throw DeckError.message("The source is now running. Refresh the configuration preview before applying changes.") }
            let currentToken = try SharingConfigurationPlanner.previewToken(profile: profile, world: world, source: source, target: target, inspection: inspection, plan: plan)
            guard expectedPreviewToken == currentToken else { throw DeckError.message("Configuration changed after review. Refresh the before/after preview; no changes were applied.") }
        }
        let deferredKeys = expectedPreviewToken == nil ? plan.requiresReview : []
        for key in deferredKeys {
            plan.desired.removeValue(forKey: key)
            if key.hasPrefix("mcp_servers.") {
                let name = String(key.dropFirst("mcp_servers.".count))
                plan.nextLedger?.entries[name] = plan.previousLedger?.entries[name]
            }
        }
        let desired = plan.desired
        var links: [LinkRecovery] = []
        for resource in inspection.resources where Self.names.contains(resource.id) && resource.state == .pending {
            if capabilitiesOnly && resource.id == "memories" && plan.desired["memories.generate_memories"] != .bool(false) {
                continue
            }
            try Self.validateLinkTarget(profile: profile, path: resource.targetPath)
            links.append(LinkRecovery(target: resource.targetPath, source: resource.sourcePath))
        }
        let previous = Dictionary(uniqueKeysWithValues: desired.keys.map { ($0, Self.value(in: target.values, key: $0)) })
        let changes = desired.filter { !Self.equal($0.value, previous[$0.key] ?? .null) }
        if capabilitiesOnly, plan.previousLedger == nil, plan.nextLedger?.entries.isEmpty == true {
            plan.nextLedger = nil
        }
        if capabilitiesOnly && changes.isEmpty && links.isEmpty && plan.previousLedger == plan.nextLedger {
            return ConfigurationTransaction(profileID: profile.id, title: "Shared capabilities",
                detail: "No managed changes needed.", state: .applied)
        }
        var record = RecoveryRecord(profile: profile, kind: "configuration", worldSourcePath: world.sourceHome, previousValues: previous, appliedValues: desired, previousLedger: plan.previousLedger, appliedLedger: plan.nextLedger)
        var transaction = try recoveryStore.saveRecovery(record, title: "Apply shared configuration")
        do {
            guard await runtime(profile).state == .closed else { throw DeckError.message("Profile opened during preparation. Nothing was applied.") }
            try Task.checkCancellation()
            if !changes.isEmpty { try await writeConfiguration(profile, expected: target, edits: changes) }
            if capabilitiesOnly && links.contains(where: { URL(fileURLWithPath: $0.target).lastPathComponent == "memories" }) {
                let checked = try await readConfiguration(profile)
                guard Self.value(in: checked.effectiveValues ?? checked.values, key: "memories.generate_memories") == .bool(false) else {
                    throw DeckError.message("The provider did not confirm read-only shared memories.")
                }
            }
            do {
                let profileLock = try ProfileOperationLock(home: profile.canonicalHome)
                defer { withExtendedLifetime(profileLock) {} }
                for link in links {
                try Self.validateLinkTarget(profile: profile, path: link.target)
                guard await runtime(profile).state == .closed else { throw DeckError.message("Profile opened while applying shared paths. Remaining changes were stopped.") }
                guard !Self.pathExists(URL(fileURLWithPath: link.target)) else { throw DeckError.message("A shared path changed during preparation. Configuration recovery is available.") }
                try files.createDirectory(at: URL(fileURLWithPath: link.target).deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.createSymbolicLink(atPath: link.target, withDestinationPath: link.source)
                record.links.append(link)
                try recoveryStore.updateRecovery(record, transaction: transaction)
                }
            }
            let checked = try await readConfiguration(profile)
            guard desired.allSatisfy({ Self.equal(Self.value(in: checked.values, key: $0.key), $0.value) }) else { throw DeckError.message("Provider configuration did not match the requested values. Use recovery before retrying.") }
            try recoveryStore.writeLedger(plan.nextLedger, profile: profile)
            transaction.state = plan.resources.contains(where: { $0.state == .conflict }) ? .conflict : (source == nil || !deferredKeys.isEmpty || plan.resources.contains(where: { $0.state == .unavailable })) ? .pending : .applied
            let finalInspection = await inspect(profile: profile, world: world)
            let required = Set(["skills", "AGENTS.md", "memories"])
            transaction.safeToLaunch = finalInspection.resources.filter { required.contains($0.id) }.allSatisfy { $0.state == .shared }
            transaction.detail = "Shared file sources and applied configuration were verified. Memory documents and account data were not written."
            if source == nil { transaction.detail += " Custom instructions, plugin enablement, other preferences and MCP changes remain pending until the canonical profile closes." }
            if !deferredKeys.isEmpty { transaction.detail += " Existing values were preserved for \(deferredKeys.sorted().joined(separator: ", ")). Review their before/after preview to apply them." }
            if plan.resources.contains(where: { $0.state == .conflict }) { transaction.detail += " Externally changed MCP definitions were preserved and require review." }
            if plan.resources.contains(where: { $0.state == .unavailable }) { transaction.detail += " Some selected MCP definitions are absent from the source." }
            return transaction
        } catch {
            transaction.state = .failed
            transaction.safeToLaunch = false
            transaction.detail = "Application stopped: \(error.localizedDescription) Recovery is available for any applied changes."
            return transaction
        }
    }

    /// Synchronize selected, portable preferences from the canonical source.
    /// The native provider writes only the explicit leaves, never a desktop
    /// settings table or account data. A retained client without evidence for a
    /// setting defers that leaf rather than assuming the schema supports it.
    func synchronizePortablePreferences(profile: Profile, world: SharedWorld, allProfiles: [Profile]) async throws -> ConfigurationTransaction? {
        guard profile.automaticallySharesResources else { return nil }
        guard let source = allProfiles.first(where: { $0.canonicalHome == URL(fileURLWithPath: world.sourceHome).resolvingSymlinksInPath().path }),
              world.memoryOwnerID == nil || world.memoryOwnerID == source.id else {
            return pending(profile, "Canonical source is unavailable for portable preferences.")
        }
        guard source.id != profile.id, source.canonicalHome != profile.canonicalHome else { return nil }
        guard await runtime(profile).state == .closed else {
            return pending(profile, "Close this profile before synchronizing portable preferences.")
        }
        let lock = try acquireWorldLock(world)
        defer { flock(lock, LOCK_UN); Darwin.close(lock) }
        let sourceValues: [String: JSONValue]
        if await runtime(source).state == .closed {
            sourceValues = try await readConfiguration(source).values
        } else {
            sourceValues = try await readOpenSource(source)
        }
        try Task.checkCancellation()
        let target = try await readConfiguration(profile)
        let plan = PortablePreferencePolicy.plan(profile: profile, world: world, sourceValues: sourceValues, targetValues: target.values)
        let changes = plan.changes
        let previous = plan.previous
        let deferredDetail = plan.deferredDetail
        guard !changes.isEmpty else {
            return deferredDetail.isEmpty ? nil : pending(profile, "Portable preferences are unchanged." + deferredDetail)
        }
        // Keep only the validated scalar leaves in the protected recovery file.
        // A batch rejected by a retained provider remains retryable and cannot
        // prevent the native client from opening.
        let record = RecoveryRecord(profile: profile, kind: "configuration", worldSourcePath: world.sourceHome, previousValues: previous, appliedValues: changes)
        var transaction = try recoveryStore.saveRecovery(record, title: "Synchronize portable preferences")
        do {
            try Task.checkCancellation()
            try await writeConfiguration(profile, expected: target, edits: changes)
            let checked = try await readConfiguration(profile)
            guard changes.allSatisfy({ Self.equal(Self.value(in: checked.values, key: $0.key), $0.value) }) else {
                throw DeckError.message("Provider readback did not confirm all portable preference edits.")
            }
            transaction.state = .applied
            transaction.detail = "Saved and verified \(changes.count) portable preference settings." + deferredDetail
        } catch {
            transaction.state = .failed
            // Provider error messages might include config details. Keep the
            // failure report restricted to the approved key names and count.
            transaction.detail = "Portable preference write or readback failed; recovery retained for \(changes.count) attempted settings." + deferredDetail
        }
        return transaction
    }

    func reconcileSkillLink(profile: Profile, world: SharedWorld) async throws -> HealthState {
        guard await runtime(profile).state == .closed else { return .pending }
        let lock = try ProfileOperationLock(home: profile.canonicalHome)
        defer { withExtendedLifetime(lock) {} }
        guard let skill = await inspect(profile: profile, world: world).resources.first(where: { $0.id == "skills" }) else {
            return .unavailable
        }
        guard skill.state == .pending else { return skill.state }
        try Self.validateLinkTarget(profile: profile, path: skill.targetPath)
        guard await runtime(profile).state == .closed else { return .pending }
        let target = URL(fileURLWithPath: skill.targetPath)
        guard !Self.pathExists(target) else { return .conflict }
        try files.createSymbolicLink(atPath: skill.targetPath, withDestinationPath: skill.sourcePath)
        let source = URL(fileURLWithPath: skill.sourcePath)
        return target.resolvingSymlinksInPath().path == source.resolvingSymlinksInPath().path ? .shared : .error
    }

    func readInstructions(world: SharedWorld) async throws -> (String, String) {
        let path = URL(fileURLWithPath: world.sourceHome).appendingPathComponent("AGENTS.md").resolvingSymlinksInPath()
        let data = try Data(contentsOf: path)
        guard data.count <= 2_000_000, let text = String(data: data, encoding: .utf8) else { throw DeckError.message("Instructions must be UTF-8 text smaller than 2 MB.") }
        return (text, Self.hash(data))
    }

    func saveInstructions(world: SharedWorld, text: String, expectedHash: String) async throws -> ConfigurationTransaction {
        guard let data = text.data(using: .utf8), data.count <= 2_000_000 else { throw DeckError.message("Instructions exceed the 2 MB editing limit.") }
        let path = URL(fileURLWithPath: world.sourceHome).appendingPathComponent("AGENTS.md").resolvingSymlinksInPath()
        return try withFileLock(path) {
            let old = try Data(contentsOf: path)
            let permissions = try files.attributesOfItem(atPath: path.path)[.posixPermissions]
            guard Self.hash(old) == expectedHash else { throw DeckError.message("Instructions changed since you opened the editor. Reload and compare before saving.") }
            let record = RecoveryRecord(profile: nil, kind: "instructions", instructionPath: path.path, previousText: String(data: old, encoding: .utf8), appliedHash: Self.hash(data))
            var transaction = try recoveryStore.saveRecovery(record, title: "Edit shared instructions")
            try data.write(to: path, options: .atomic)
            if let permissions { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: path.path) }
            transaction.state = .applied
            transaction.detail = "Canonical instructions saved. Existing tasks may require a new conversation to load changes."
            return transaction
        }
    }

    func restore(transaction: ConfigurationTransaction) async throws {
        let record = try recoveryStore.loadRecovery(transaction: transaction)
        let worldLock = try record.worldSourcePath.map { try acquireWorldLock(SharedWorld(sourceHome: $0)) }
        defer { if let worldLock { flock(worldLock, LOCK_UN); Darwin.close(worldLock) } }
        if record.kind == "instructions", let path = record.instructionPath, let text = record.previousText {
            let destination = URL(fileURLWithPath: path)
            try withFileLock(destination) {
                guard Self.hash(try Data(contentsOf: destination)) == record.appliedHash else { throw DeckError.message("Instructions changed after this edit. Automatic recovery would overwrite newer work.") }
                let permissions = try files.attributesOfItem(atPath: destination.path)[.posixPermissions]
                try Data(text.utf8).write(to: destination, options: .atomic)
                if let permissions { try files.setAttributes([.posixPermissions: permissions], ofItemAtPath: destination.path) }
            }
        } else if let profile = record.profile {
            guard await runtime(profile).state == .closed else { throw DeckError.message("Close the affected profile before restoring configuration.") }
            try validateRecoveryLinks(record.links, profile: profile)
            if record.previousLedger != nil || record.appliedLedger != nil {
                let ledger = try recoveryStore.readLedger(profile: profile)
                guard try SharingConfigurationPlanner.ledgerHash(ledger) == SharingConfigurationPlanner.ledgerHash(record.appliedLedger) || SharingConfigurationPlanner.ledgerHash(ledger) == SharingConfigurationPlanner.ledgerHash(record.previousLedger) else { throw DeckError.message("Managed MCP ownership changed after this transaction. Review before restoring.") }
            }
            let current = try await readConfiguration(profile)
            guard record.appliedValues.allSatisfy({ Self.equal(Self.value(in: current.values, key: $0.key), $0.value) || Self.equal(Self.value(in: current.values, key: $0.key), record.previousValues[$0.key] ?? .null) }) else { throw DeckError.message("Managed configuration changed after this transaction. Review the difference before restoring.") }
            if !record.previousValues.isEmpty { try await writeConfiguration(profile, expected: current, edits: record.previousValues) }
            let profileLock = try ProfileOperationLock(home: profile.canonicalHome)
            defer { withExtendedLifetime(profileLock) {} }
            guard await runtime(profile).state == .closed else { throw DeckError.message("The profile opened before link recovery. Close it and retry.") }
            try validateRecoveryLinks(record.links, profile: profile)
            for link in record.links {
                let destination = URL(fileURLWithPath: link.target)
                if (try? files.destinationOfSymbolicLink(atPath: destination.path)) == link.source { try files.removeItem(at: destination) }
            }
            if record.previousLedger != nil || record.appliedLedger != nil { try recoveryStore.writeLedger(record.previousLedger, profile: profile) }
        } else { throw DeckError.message("Recovery record is incomplete.") }
    }

    func discoverSkills(world: SharedWorld) async -> [SharedResource] {
        let root = URL(fileURLWithPath: world.sourceHome).appendingPathComponent("skills")
        var remainingEntries = 512
        var result: [SharedResource] = []
        func issue(_ path: URL, _ detail: String) -> SharedResource {
            SharedResource(id: path.path, name: path.deletingLastPathComponent().lastPathComponent, sourcePath: path.path, targetPath: path.path, state: .error, detail: detail)
        }
        func children(_ directory: URL) -> [URL]? {
            guard files.isReadableFile(atPath: directory.path) else { return nil }
            var enumerationFailed = false
            guard let enumerator = files.enumerator(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsSubdirectoryDescendants, .skipsPackageDescendants], errorHandler: { _, _ in enumerationFailed = true; return false }) else { return nil }
            var values: [URL] = []
            while remainingEntries > 0, let item = enumerator.nextObject() as? URL {
                remainingEntries -= 1
                if item.lastPathComponent.hasPrefix(".") && item.lastPathComponent != ".system" { continue }
                var isDirectory: ObjCBool = false
                if files.fileExists(atPath: item.path, isDirectory: &isDirectory), isDirectory.boolValue { values.append(item) }
            }
            guard !enumerationFailed else { return nil }
            return values.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
        func readEntry(_ entry: URL) -> SharedResource {
            do {
                let resolved = entry.resolvingSymlinksInPath()
                let metadata = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard metadata.isRegularFile == true else { return issue(entry, "SKILL.md is not a regular file.") }
                guard let size = metadata.fileSize, size <= 1_048_576 else { return issue(entry, "SKILL.md exceeds the 1 MiB inspection limit.") }
                let handle = try FileHandle(forReadingFrom: resolved)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 1_048_577) ?? Data()
                guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else { return issue(entry, "SKILL.md must be UTF-8 text no larger than 1 MiB.") }
                let lines = text.components(separatedBy: .newlines)
                guard lines.first?.trimmingCharacters(in: .whitespaces) == "---", let closing = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return issue(entry, "Skill frontmatter is missing or unterminated.") }
                let header = lines[1..<closing]
                guard let nameLine = header.first(where: { $0.hasPrefix("name:") }) else { return issue(entry, "Skill frontmatter has no name.") }
                var name = String(nameLine.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if name.count >= 2, (name.first == "\"" && name.last == "\"") || (name.first == "'" && name.last == "'") { name.removeFirst(); name.removeLast() }
                guard !name.isEmpty, name.count <= 256, name != "|", name != ">" else { return issue(entry, "Skill name is missing or uses unsupported multiline metadata.") }
                return SharedResource(id: entry.path, name: name, sourcePath: entry.path, targetPath: entry.path, state: .unchecked, detail: "Source name and frontmatter inspected. Provider parsing, compatibility and task discovery remain unverified.", revision: Self.hash(data))
            } catch { return issue(entry, "Could not read SKILL.md. Check the file, its link and read permissions.") }
        }
        guard files.fileExists(atPath: root.path), let direct = children(root) else { return [issue(root.appendingPathComponent("SKILL.md"), "The canonical skills folder is unavailable.")] }
        for folder in direct {
            let entry = folder.appendingPathComponent("SKILL.md")
            if Self.pathExists(entry) { result.append(readEntry(entry)); continue }
            guard remainingEntries > 0 else { break }
            guard let nested = children(folder), !nested.isEmpty else { result.append(issue(entry, "This skill folder has no SKILL.md and no child skill folders.")); continue }
            for child in nested {
                let nestedEntry = child.appendingPathComponent("SKILL.md")
                result.append(Self.pathExists(nestedEntry) ? readEntry(nestedEntry) : issue(nestedEntry, "No SKILL.md found within the supported two-level layout."))
            }
        }
        if remainingEntries == 0 { result.append(issue(root.appendingPathComponent("inspection-limit"), "Inspection stopped at 512 directory entries. Additional skills were not inspected.")) }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    struct ConfigurationSnapshot: Sendable {
        var values: [String: JSONValue]
        var version: String
        var effectiveValues: [String: JSONValue]? = nil
        var userFile: String? = nil
    }
    func readConfiguration(_ profile: Profile) async throws -> ConfigurationSnapshot {
        let response = try await rpc(profile, "config/read", .object(["includeLayers": .bool(true)]))
        guard response.object?["config"]?.object != nil else { throw DeckError.message("Provider returned no configuration.") }
        guard case .array(let layers) = response.object?["layers"],
              let layer = layers.first(where: { layer in
                  guard layer["name"]["type"].string == "user", let file = layer["name"]["file"].string,
                        file.hasPrefix("/") else { return false }
                  let url = URL(fileURLWithPath: file).standardizedFileURL
                  return url.lastPathComponent == "config.toml" &&
                      NativeAdapter.canonical(url.deletingLastPathComponent().path) == profile.canonicalHome
              }),
              let file = layer["name"]["file"].string,
              let version = layer.object?["version"]?.string else { throw DeckError.message("Provider did not expose a matching versioned user configuration. Safe writes are unavailable.") }
        // Preserve user-layer absence on recovery rather than materializing managed defaults.
        guard let userValues = layer.object?["config"]?.object else { throw DeckError.message("The provider user configuration layer has an unsupported shape. No merged defaults will be written.") }
        return ConfigurationSnapshot(values: userValues, version: version, effectiveValues: response["config"].object, userFile: file)
    }

    func applyIntegrationEdit(profile: Profile, edits: [String: JSONValue], title: String,
                              expectedVersion: String? = nil) async throws -> ConfigurationTransaction {
        guard await runtime(profile).state == .closed else { return pending(profile, "Close this profile to apply the integration change.") }
        let current = try await readConfiguration(profile)
        guard expectedVersion.map({ $0 == current.version }) ?? true else {
            return pending(profile, "Configuration changed during setup. Profile Deck will retry with the latest settings.")
        }
        let previous = Dictionary(uniqueKeysWithValues: edits.keys.map { ($0, Self.value(in: current.values, key: $0)) })
        var transaction = try recoveryStore.saveRecovery(RecoveryRecord(profile: profile, kind: "configuration", previousValues: previous, appliedValues: edits), title: title)
        do {
            try await writeConfiguration(profile, expected: current, edits: edits)
            let checked = try await readConfiguration(profile)
            guard edits.allSatisfy({ Self.equal(Self.value(in: checked.values, key: $0.key), $0.value) }) else { throw DeckError.message("The provider did not confirm the requested integration setting.") }
            transaction.state = .applied; transaction.detail = "Configuration saved and verified. Existing loaded tools are not terminated."
        } catch { transaction.state = .failed; transaction.detail = "\(error.localizedDescription) Recovery record retained." }
        return transaction
    }

    private func writeConfiguration(_ profile: Profile, expected: ConfigurationSnapshot, edits: [String: JSONValue]) async throws {
        guard await runtime(profile).state == .closed else { throw DeckError.message("Profile is no longer closed. Apply was stopped.") }
        guard let userFile = expected.userFile else { throw DeckError.message("The versioned user configuration path is unavailable.") }
        _ = try await rpc(profile, "config/batchWrite", .object(["expectedVersion": .string(expected.version), "filePath": .string(userFile), "reloadUserConfig": .bool(false), "edits": .array(edits.sorted { $0.key < $1.key }.map { .object(["keyPath": .string($0.key), "value": $0.value, "mergeStrategy": .string("replace")]) })]))
    }
    private func pending(_ profile: Profile, _ detail: String) -> ConfigurationTransaction { ConfigurationTransaction(profileID: profile.id, title: "Shared configuration pending", detail: detail, state: .pending) }
    static func validatePluginRuntimeLocation(_ profile: Profile) throws {
        let home = profile.canonicalHome
        for suffix in ["plugins", "plugins/cache"] {
            let resolved = URL(fileURLWithPath: profile.homePath).appendingPathComponent(suffix).resolvingSymlinksInPath().standardizedFileURL.path
            guard resolved.hasPrefix(home + "/") else {
                throw DeckError.message("The plugin runtime resolves outside this profile. Keep executable plugin packages local to the native profile; existing files were preserved.")
            }
        }
    }

    static func validateLinkTarget(profile: Profile, path: String) throws {
        let target = URL(fileURLWithPath: path).standardizedFileURL
        let allowed = names.map { URL(fileURLWithPath: profile.homePath).appendingPathComponent($0).standardizedFileURL.path }
        guard allowed.contains(target.path) else { throw DeckError.message("Shared path is outside the managed relative-path allowlist.") }
        let parent = target.deletingLastPathComponent().resolvingSymlinksInPath().path
        let home = profile.canonicalHome
        guard parent == home || parent.hasPrefix(home + "/") else { throw DeckError.message("The shared path's parent resolves outside this profile. Review the existing folder link before applying changes.") }
    }
    private func validateRecoveryLinks(_ links: [LinkRecovery], profile: Profile) throws {
        for link in links {
            try Self.validateLinkTarget(profile: profile, path: link.target)
            if Self.pathExists(URL(fileURLWithPath: link.target)), (try? files.destinationOfSymbolicLink(atPath: link.target)) != link.source {
                throw DeckError.message("A shared link was replaced or retargeted after this transaction. Review it before restoring; no newer link will be removed.")
            }
        }
    }
    private func acquireWorldLock(_ world: SharedWorld) throws -> Int32 {
        let path = URL(fileURLWithPath: world.sourceHome).appendingPathComponent(".profile-deck-sharing.lock").path
        let descriptor = Darwin.open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DeckError.message("Cannot acquire the shared-world change lock.") }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { Darwin.close(descriptor); throw DeckError.message("Another shared-world change is in progress.") }
        return descriptor
    }
    private func withFileLock<T>(_ path: URL, operation: () throws -> T) throws -> T {
        let descriptor = open(path.deletingLastPathComponent().appendingPathComponent(".profile-deck-instructions.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DeckError.message("Cannot acquire instruction edit lock.") }
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw DeckError.message("Another instruction edit is in progress.") }
        return try operation()
    }
}
