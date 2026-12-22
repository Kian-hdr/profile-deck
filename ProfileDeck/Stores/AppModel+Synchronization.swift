import Foundation
import AppKit
import OSLog

extension AppModel {
    func startCapabilityMonitoring() {
        guard !isPreparingToQuit, capabilityTimer == nil else { return }
        capabilityTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self else { return }
                queueCapabilities()
            }
        }
    }

    func queueCapabilities() {
        guard monitoringEnabled else { return }
        guard registryLoaded, storageAvailable, !isDemo, !isPreparingToQuit, opening.isEmpty, capabilityTask == nil else { return }
        capabilityTask = Task { [weak self] in
            guard let self else { return }
            defer { capabilityTask = nil }
            let world = deck.world
            let profiles = deck.profiles
            let fingerprint = await Task.detached(priority: .utility) {
                let home = URL(fileURLWithPath: world.sourceHome)
                let projectFingerprint = PortableProjectSync.sourceFingerprint(home: world.sourceHome) ?? "projects-unavailable"
                return [world.revision, projectFingerprint] + ["config.toml", "plugins", "skills"].map { name in
                    let url = home.appendingPathComponent(name).resolvingSymlinksInPath()
                    let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                    return "\(values?.contentModificationDate?.timeIntervalSince1970 ?? -1):\(values?.fileSize ?? -1)"
                }
            }.value.joined(separator: ":")
            if capabilitySourceVersion != fingerprint {
                capabilitySourceVersion = fingerprint
                capabilityChecks.removeAll()
            }
            let ids = Set(profiles.map(\.id))
            capabilityChecks = capabilityChecks.filter { ids.contains($0.key) }
            await provisioning.retainProfiles(ids)
            let eligible = profiles.filter { profile in
                !opening.contains(profile.id) && (capabilityChecks[profile.id].map { $0.next <= Date() } ?? true)
            }
            var portableResults: [UUID: Bool] = [:]
            // Prepare portable project and UI preferences for every eligible
            // closed target before slower network capability discovery.
            for profile in eligible {
                guard !Task.isCancelled, deck.world.revision == world.revision else { return }
                guard canReconcile(profile) else { continue }
                capabilityProfileID = profile.id
                beginUpdateWork()
                portableResults[profile.id] = await synchronizePortableProfile(profile, world: world, profiles: profiles)
                endUpdateWork()
                capabilityProfileID = nil
            }
            for profile in eligible {
                guard !Task.isCancelled, deck.world.revision == world.revision else { return }
                guard let portableComplete = portableResults[profile.id], canReconcile(profile) else { continue }
                capabilityProfileID = profile.id
                beginUpdateWork()
                let capabilitiesComplete = await provisioning.reconcile(profile, world: world, profiles: profiles)
                endUpdateWork()
                capabilityProfileID = nil
                guard !Task.isCancelled else { return }
                let complete = portableComplete && capabilitiesComplete
                let failures = complete ? 0 : min(5, (capabilityChecks[profile.id]?.failures ?? 0) + 1)
                let delay = complete ? 900 : min(900, 30 * pow(2, Double(failures)))
                capabilityChecks[profile.id] = (Date().addingTimeInterval(delay), failures)
            }
        }
    }

    private func canReconcile(_ profile: Profile) -> Bool {
        !opening.contains(profile.id) && deck.profiles.contains {
            $0.id == profile.id && $0.homePath == profile.homePath && $0.dataPath == profile.dataPath
                && $0.appPath == profile.appPath && $0.automaticSharing == profile.automaticSharing
        }
    }

    /// Reconcile portable resources through their native readers/writers. A
    /// running target is never edited. Shared-profile settings are independent
    /// of native sign-in, account state and chat/thread storage.
    func synchronizePortableProfile(_ profile: Profile, world: SharedWorld, profiles: [Profile]) async -> Bool {
        guard profile.automaticallySharesResources else {
            setPortableSyncStatus(nil, for: profile.id)
            return true
        }
        guard profile.canonicalHome != NativeAdapter.canonical(world.sourceHome) else {
            setPortableSyncStatus("Shared source", for: profile.id)
            return true
        }
        guard !Task.isCancelled, profile.pendingClientVersion == nil,
              !portableSyncingProfiles.contains(profile.id),
              await native.inspect(profile: profile).state == .closed else {
            setPortableSyncStatus("Sync when closed", for: profile.id)
            return false
        }
        portableSyncingProfiles.insert(profile.id)
        defer { portableSyncingProfiles.remove(profile.id) }
        var preferencesComplete = true
        var projectsComplete = true
        do {
            if let transaction = try await shared.synchronizePortablePreferences(profile: profile, world: world, allProfiles: profiles) {
                preferencesComplete = transaction.state == .applied && !transaction.detail.contains("Deferred")
                if transaction.recoveryPath != nil {
                    deck.transactions.append(transaction)
                    persist()
                }
            }
        } catch {
            preferencesComplete = false
            if let error = error as? ProviderRPCError { record("Synchronization", "Portable preferences deferred: \(error.localizedDescription)") }
        }
        guard !Task.isCancelled, deck.profiles.contains(where: {
            $0.id == profile.id && $0.automaticallySharesResources && $0.canonicalHome == profile.canonicalHome
                && $0.canonicalData == profile.canonicalData && $0.appPath == profile.appPath
        }) else { return false }
        do {
            let result = try await portableProjects.reconcile(profile: profile, world: world, profiles: profiles)
            projectsComplete = result.conflicts == 0
            if result.created + result.updated + result.moved > 0 {
                record("Synchronization", "Verified \(result.sourceCount - result.conflicts) portable projects after synchronization.")
            }
            if result.conflicts > 0 {
                setPortableSyncStatus("Projects need review · \(result.conflicts) unresolved matches", for: profile.id)
            }
        } catch {
            projectsComplete = false
            setPortableSyncStatus("Project synchronization pending", for: profile.id)
            if let reason = error as? PortableProjectSyncError { record("Synchronization", reason.localizedDescription) }
            else if let reason = error as? ProviderRPCError { record("Synchronization", reason.localizedDescription) }
        }
        if projectsComplete {
            setPortableSyncStatus(preferencesComplete ? "Projects and settings synced" : "Projects synced · Some settings pending", for: profile.id)
        }
        return preferencesComplete && projectsComplete
    }

    func refreshIntegrations() async {
        guard !isDemo else { return }
        let found = await integrations.inventory(profiles: deck.profiles, world: deck.world)
        let desired = deck.integrations.filter { $0.profileID == nil }
        deck.integrations = desired + found.filter { item in !desired.contains(where: { $0.id == item.id && item.profileID == nil }) }
        persist()
    }
    func discoverSkills() async -> [SharedResource] {
        if isDemo { return [SharedResource(id:"demo-writing",name:"Writing",sourcePath:"/Example/Shared/skills/writing/SKILL.md",targetPath:"",state:.shared,detail:"Illustrative shared skill.")] }
        return await shared.discoverSkills(world:deck.world)
    }
    func inspectCandidates(world:SharedWorld) async -> [UUID:SharedInspection] {
        var results:[UUID:SharedInspection]=[:]
        for profile in candidates { if Task.isCancelled { return results }; results[profile.id] = await shared.inspect(profile:profile,world:world) }
        return results
    }

    func saveWorld(_ world: SharedWorld) {
        guard opening.isEmpty else { errorMessage = "Wait for profiles to finish opening before changing shared sources."; return }
        guard URL(fileURLWithPath: world.sourceHome).resolvingSymlinksInPath().path == URL(fileURLWithPath: deck.world.sourceHome).resolvingSymlinksInPath().path else { errorMessage = "Changing the canonical source requires a verified memory-owner handover. The current shared source is preserved."; return }
        // Ownership changes require a dedicated validated handover; this UI edits paths only.
        var updated = world; updated.memoryOwnerID = deck.world.memoryOwnerID
        updated.revision = UUID().uuidString; updated.updatedAt = Date(); deck.world = updated; persist()
        Task { await refresh() }
    }
    func previewSharing(_ profile:Profile) async throws -> SharingService.ConfigurationPreview {
        if isDemo { return SharingService.ConfigurationPreview(resources:[],token:nil,detail:"Demo preview. No native configuration will be changed.") }
        return try await shared.preview(profile:profile,world:deck.world,allProfiles:deck.profiles)
    }
    func applySharing(_ profile: Profile, expectedPreviewToken:String? = nil) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { let tx = try await shared.apply(profile: profile, world: deck.world, allProfiles: deck.profiles,expectedPreviewToken:expectedPreviewToken); deck.transactions.append(tx); persist(); await refresh() } catch { report(error) } } }
    func readInstructions() async throws -> (String,String) { if isDemo { return ("# Shared instructions\n\nOne canonical instruction source for every profile.", "demo") }; return try await shared.readInstructions(world: deck.world) }
    func saveInstructions(text: String, expectedHash: String) async throws { beginUpdateWork(); defer { endUpdateWork() }; try requireLiveOperation(); let tx = try await shared.saveInstructions(world: deck.world, text: text, expectedHash: expectedHash); deck.transactions.append(tx); deck.world.revision = UUID().uuidString; persist(); await refresh() }
    func restore(_ transaction: ConfigurationTransaction) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { try await shared.restore(transaction: transaction); if let i = deck.transactions.firstIndex(where: { $0.id == transaction.id }) { deck.transactions[i].state = .restored }; persist(); await refresh() } catch { report(error) } } }
    func performIntegration(action: String, integration: IntegrationStatus) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { let result = try await integrations.perform(action: action, integration: integration, profiles: deck.profiles, world: deck.world); deck.transactions.append(contentsOf: result); persist(); await refreshIntegrations() } catch { report(error) } } }
    func mcpConnectionConfiguration(for profileID: UUID) -> MCPConnectionConfiguration? {
        guard !isDemo, registryLoaded, storageAvailable,
              let profile = deck.profiles.first(where: { $0.id == profileID && $0.localThreadLinksEnabled != false }),
              let executable = Bundle.main.resourceURL?.appendingPathComponent("ProfileDeckThreadBridge"),
              FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return MCPConnectionConfiguration(executablePath: executable.path, profileHome: profile.canonicalHome,
                                          registryPath: storageDirectory.appendingPathComponent("deck.sqlite").path)
    }

    func enableLocalThreadLinks(profileID: UUID?) {
        guard allowLiveOperation(), let index = deck.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        deck.profiles[index].localThreadLinksEnabled = true
        deck.profiles[index].localThreadBridgePath = nil
        pendingLocalThreadLinkIDs.insert(deck.profiles[index].id)
        attemptedLocalThreadLinks.remove(deck.profiles[index].id)
        persist()
        let profile = deck.profiles[index]
        Task { await applyLocalThreadLinks(for: profile) }
    }
    func enableLocalThreadLinksForAll() {
        guard allowLiveOperation() else { return }
        for index in deck.profiles.indices {
            deck.profiles[index].localThreadLinksEnabled = true
            deck.profiles[index].localThreadBridgePath = nil
            pendingLocalThreadLinkIDs.insert(deck.profiles[index].id)
            attemptedLocalThreadLinks.remove(deck.profiles[index].id)
        }
        persist()
        Task { for profile in deck.profiles { await applyLocalThreadLinks(for: profile) } }
    }
    func applyLocalThreadLinks(for profile: Profile) async {
        guard !configuringLocalThreadLinks.contains(profile.id) else { return }
        configuringLocalThreadLinks.insert(profile.id)
        defer { configuringLocalThreadLinks.remove(profile.id) }
        guard let current = deck.profiles.first(where: { $0.id == profile.id }), current.localThreadLinksEnabled == true,
              current.canonicalHome == profile.canonicalHome else { return }
        guard let connection = mcpConnectionConfiguration(for: current.id) else {
            errorMessage = "The local thread reader is missing from this Profile Deck build."
            return
        }
        let executable = URL(fileURLWithPath: connection.executablePath)
        if (await native.inspect(profile: current)).state != .closed {
            pendingLocalThreadLinkIDs.insert(profile.id)
            return
        }
        // Avoid a repeated write on each monitor tick after a failure. A new
        // launch or explicit Enable action retries with current source state.
        attemptedLocalThreadLinks.insert(profile.id)
        beginUpdateWork(); defer { endUpdateWork() }
        do {
            let key = MCPConnectionConfiguration.serverName
            let config = try await shared.readConfiguration(current)
            let configured = config.values["mcp_servers"]?.object?[key]?.object
            var desired = configured ?? [:]
            if let configured {
                guard configured["enabled"]?.bool != false,
                      let command = configured["command"]?.string,
                      command == executable.path || command == current.localThreadBridgePath else {
                    // Respect an explicitly disabled server or a custom transport.
                    pendingLocalThreadLinkIDs.remove(current.id)
                    return
                }
            }
            var environment = configured?["env"]?.object ?? [:]
            let registry = connection.registryPath
            if let customHome = environment["CODEX_HOME"]?.string,
               NativeAdapter.canonical(customHome) != current.canonicalHome {
                pendingLocalThreadLinkIDs.remove(current.id)
                return
            }
            if let customRegistry = environment["PROFILE_DECK_DATABASE"]?.string,
               NativeAdapter.canonical(customRegistry) != NativeAdapter.canonical(registry) {
                pendingLocalThreadLinkIDs.remove(current.id)
                return
            }
            var installed = configured?["command"]?.string == executable.path
                && environment["CODEX_HOME"]?.string == current.canonicalHome
                && environment["PROFILE_DECK_DATABASE"]?.string == registry
            if !installed {
                desired["command"] = .string(executable.path)
                environment["CODEX_HOME"] = .string(current.canonicalHome)
                environment["PROFILE_DECK_DATABASE"] = .string(registry)
                desired["env"] = .object(environment)
                let tx = try await shared.applyIntegrationEdit(profile: current, edits: [
                    "mcp_servers.\(key)": .object(desired)
                ], title: "Enable local Codex thread links", expectedVersion: config.version)
                if tx.state == .pending { attemptedLocalThreadLinks.remove(profile.id); return }
                deck.transactions.append(tx)
                installed = tx.state == .applied
            }
            if installed, let index = deck.profiles.firstIndex(where: { $0.id == profile.id }) {
                deck.profiles[index].localThreadBridgePath = executable.path
                pendingLocalThreadLinkIDs.remove(profile.id)
            }
            persist()
        } catch is CancellationError {
            // Retry after startup or the next normal client close.
        } catch {
            Logger(subsystem: "space.exlumina.profiledeck", category: "ThreadBridge")
                .error("Thread bridge verification failed for a registered profile")
        }
    }
    func openMCPBrowser(profileID: UUID?, copiedLink: Bool = false) {
        guard allowLiveOperation() else { return }
        guard let profile = deck.profiles.first(where: { $0.id == profileID }) else {
            errorMessage = "Select the Codex account that started the MCP sign-in, then open its account browser."
            return
        }
        let link = copiedLink ? NSPasteboard.general.string(forType: .string) ?? "" : nil
        Task {
            do { try await MCPBrowserService.open(profile: profile, copiedAuthorizationLink: link) }
            catch { report(error) }
        }
    }
    func copyMCPLoginCommand(profileID: UUID, serverName: String) {
        guard let profile = deck.profiles.first(where: { $0.id == profileID }) else {
            errorMessage = "Select the account that owns this MCP server before copying its sign-in command."
            return
        }
        do {
            let command = try MCPBrowserService.loginCommand(profile: profile, serverName: serverName)
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        } catch { report(error) }
    }
    @discardableResult func saveIntegration(_ integration: IntegrationStatus) -> Bool {
        var desired = integration; desired.profileID = nil
        if desired.kind == .plugin, !desired.source.isEmpty {
            do { try IntegrationService.validatePluginSelector(desired.source) }
            catch { report(error); return false }
        } else if desired.kind != .plugin { desired.source = "" }
        desired.id = integration.kind.rawValue + ":" + integration.name.lowercased()
        if let i = deck.integrations.firstIndex(where: { $0.id == desired.id && $0.profileID == nil }) { deck.integrations[i] = desired } else { deck.integrations.append(desired) }
        persist(); return true
    }
}
