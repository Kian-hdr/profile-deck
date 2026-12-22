import Foundation

extension AppModel {
    @discardableResult func addProfile(name: String, authMode: AuthMode, homePath: String, dataPath: String, adoptExisting: Bool, color: String = "blue", startAtLogin: Bool = false, automaticSharing: Bool = true, clientVersionID: String? = nil) async throws -> Profile {
        beginUpdateWork(); defer { endUpdateWork() }
        try requireLiveOperation()
        let managerRoot = storageDirectory.appendingPathComponent("Profiles")
        let id = UUID()
        var profile = Profile(id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines), authMode: authMode,
                              homePath: homePath.isEmpty ? managerRoot.appendingPathComponent(id.uuidString + "/home").path : homePath,
                              dataPath: dataPath.isEmpty ? managerRoot.appendingPathComponent(id.uuidString + "/data").path : dataPath)
        if let clientVersionID {
            guard !adoptExisting else { throw DeckError.message("Choose an isolated new profile for a retained version. Existing profile data must first pass compatibility checks.") }
            let library = clientVersionLibrary
            let record = try await Task.detached { try library.build(id: clientVersionID) }.value
            let verified = try await Task.detached { try library.inspect(URL(fileURLWithPath: record.bundlePath), source: record.source) }.value
            guard verified.id == record.id else { throw DeckError.message("The retained client has changed. Import the verified build again.") }
            profile.appPath = record.bundlePath
            profile.clientVersionID = record.id
        }
        profile.color = color; profile.createdByDeck = !adoptExisting; profile.manualOrder = deck.profiles.count
        profile.startAtLogin = startAtLogin
        profile.automaticSharing = automaticSharing
        profile.localThreadLinksEnabled = true
        try DeckLogic.validateProfile(profile, against: deck.profiles)
        if !adoptExisting {
            guard !FileManager.default.fileExists(atPath: profile.homePath), !FileManager.default.fileExists(atPath: profile.dataPath) else { throw DeckError.message("A selected folder already exists. Use Adopt existing to preserve its contents.") }
            try await Self.prepareOwnedDirectories(profile)
            // Prepare missing shared links before publishing the new profile to
            // usage readers, background provisioning or native startup. Provider
            // helpers can otherwise create independent default skill directories.
            let sourceHome = NativeAdapter.canonical(deck.world.sourceHome)
            if profile.automaticallySharesResources, deck.profiles.contains(where: { $0.canonicalHome == sourceHome }) {
                do {
                    if let bootstrap = try await shared.prepareNewProfileSources(profile: profile, world: deck.world) {
                        deck.transactions.append(bootstrap)
                    }
                } catch {
                    setPortableSyncStatus("Shared resources pending", for: profile.id)
                }
            }
        } else {
            guard FileManager.default.fileExists(atPath: profile.homePath), FileManager.default.fileExists(atPath: profile.dataPath) else { throw DeckError.message("Both existing profile folders must be available.") }
        }
        // Registration must finish independently of provider setup and quota reads.
        // Opening owns preparation and reports any failure against this saved profile.
        deck.profiles.append(profile)

        selectedProfileID = profile.id
        section = .profiles
        search = ""
        do { try await saveRegistry() }
        catch {
            let message = "Could not finish saving \(profile.name). Its folders are preserved at \(profile.homePath). Check available disk space and reopen Profile Deck. If it is absent from the list, use Adopt existing folders to recover it. \(error.localizedDescription)"
            markStorageFailure(message)
            throw DeckError.message(message)
        }
        pendingLocalThreadLinkIDs.insert(profile.id)
        scheduleRuntimeRecheck()
        queueCapabilities()
        return profile
    }

    func adopt(_ profiles: [Profile], world: SharedWorld) async throws {
        beginUpdateWork(); defer { endUpdateWork() }
        var proposed = deck.profiles
        for var profile in profiles {
            if proposed.contains(where: { $0.canonicalHome == profile.canonicalHome && $0.canonicalData == profile.canonicalData }) { continue }
            try DeckLogic.validateProfile(profile, against: proposed)
            if profile.localThreadLinksEnabled == nil { profile.localThreadLinksEnabled = true }
            if profile.localThreadLinksEnabled == true && profile.localThreadBridgePath == nil {
                pendingLocalThreadLinkIDs.insert(profile.id)
            }
            profile.manualOrder = proposed.count; proposed.append(profile)
        }
        deck.profiles = proposed; deck.world = world

        if deck.world.memoryOwnerID == nil { deck.world.memoryOwnerID = proposed.first(where: { $0.canonicalHome == URL(fileURLWithPath: world.sourceHome).resolvingSymlinksInPath().path })?.id }
        deck.onboardingComplete = true; selectedProfileID = proposed.first?.id; persist(); queueCapabilities()
        scheduleRuntimeRecheck()
    }
    func update(_ profile: Profile) {
        if opening.contains(profile.id), let current = deck.profiles.first(where: { $0.id == profile.id }), (current.homePath != profile.homePath || current.dataPath != profile.dataPath || current.authMode != profile.authMode) { errorMessage = "Wait for this profile to finish opening before changing its configuration."; return }
        do {
            try DeckLogic.validateProfile(profile, against: deck.profiles)
            if let i = deck.profiles.firstIndex(where: { $0.id == profile.id }) {
                let previous = deck.profiles[i]
                var updated = profile
                if previous.canonicalHome != profile.canonicalHome || previous.canonicalData != profile.canonicalData || previous.authMode != profile.authMode {
                    try removeBillingCredentialIfConnected(profileID: profile.id)
                }
                if previous.canonicalHome != profile.canonicalHome || previous.canonicalData != profile.canonicalData || previous.appPath != profile.appPath {
                    updated.observedAccount = nil; updated.verifiedAuthMode = nil; updated.identityCheckedAt = nil
                    // Organization association was reviewed for the old runtime only.
                    updated.billingSourceID = nil
                    deck.usage.removeAll { $0.profileID == profile.id }
                    usageChecks[profile.id] = nil; runtime[profile.id] = nil; sharing[profile.id] = nil
                }
                deck.profiles[i] = updated
                persist()
                if previous.automaticallySharesResources != updated.automaticallySharesResources {
                    setPortableSyncStatus(nil, for: profile.id)
                    capabilityChecks[profile.id] = nil
                    if capabilityProfileID == profile.id {
                        capabilityTask?.cancel()
                    }
                    queueCapabilities()
                }
            }
        } catch { report(error) }
    }
    func setNativeMenuBarIcon(_ visible: Bool, for profileID: UUID) {
        guard let index = deck.profiles.firstIndex(where: { $0.id == profileID }) else { return }
        deck.profiles[index].nativeMenuBarIconVisible = visible
        let profile = deck.profiles[index]
        pendingNativeMenuBarIconIDs.insert(profileID)
        persist()
        Task { await applyNativeMenuBarIconPreference(for: profile) }
    }
    func setAllNativeMenuBarIcons(_ visible: Bool) {
        for index in deck.profiles.indices {
            deck.profiles[index].nativeMenuBarIconVisible = visible
            pendingNativeMenuBarIconIDs.insert(deck.profiles[index].id)
        }
        persist()
        Task {
            for profile in deck.profiles { await applyNativeMenuBarIconPreference(for: profile) }
        }
    }
    func applyNativeMenuBarIconPreference(for profile: Profile) async {
        guard let current = deck.profiles.first(where: { $0.id == profile.id }),
              current.canonicalHome == profile.canonicalHome,
              let desired = current.nativeMenuBarIconVisible else { return }
        do {
            let result = try await nativeMenuBarIcons.apply(desired, to: current)
            guard deck.profiles.first(where: { $0.id == current.id })?.nativeMenuBarIconVisible == desired else { return }
            if result == .applied { pendingNativeMenuBarIconIDs.remove(current.id) }
            else { pendingNativeMenuBarIconIDs.insert(current.id) }
        } catch {
            pendingNativeMenuBarIconIDs.insert(current.id)
            errorMessage = "Could not save \(current.name)'s menu bar icon choice: \(error.localizedDescription)"
        }
    }
    func remove(_ profile: Profile) {
        guard !opening.contains(profile.id), capabilityProfileID != profile.id, !billingConnectionOperations.contains(profile.id) else { errorMessage = "Wait for this profile’s current operation to finish before removing it."; return }
        guard deck.world.memoryOwnerID != profile.id else { errorMessage = "This profile owns shared memory generation. Keep it registered until an explicit memory-owner handover is supported."; return }
        beginUpdateWork(); defer { endUpdateWork() }
        do { try removeBillingCredentialIfConnected(profileID: profile.id) }
        catch { report(error); return }
        deck.profiles.removeAll { $0.id == profile.id }; runtime[profile.id] = nil; sharing[profile.id] = nil

        pendingNativeMenuBarIconIDs.remove(profile.id)
        deck.usage.removeAll { $0.profileID == profile.id }; deck.tasks.removeAll { $0.profileID == profile.id }
        deck.integrations.removeAll { $0.profileID == profile.id }; if selectedProfileID == profile.id { selectedProfileID = deck.profiles.first?.id }
        if deck.world.memoryOwnerID == profile.id { deck.world.memoryOwnerID = nil }
        deck.diagnostics.append(DiagnosticEvent(category: "Profiles", message: "Unregistered profile; native files preserved."))
        persist(allowedRemovedProfileIDs: [profile.id])
        queueCapabilities()
    }
    func move(_ profile: Profile, offset: Int) {
        guard order == .manual else {
            errorMessage = "Choose Manual order before reordering profiles. Temporary sorts do not change the saved order."
            return
        }
        var items = DeckLogic.manuallyOrdered(deck.profiles)
        guard let i = items.firstIndex(where: { $0.id == profile.id }) else { return }
        let j = max(0, min(items.count - 1, i + offset)); items.swapAt(i,j)
        for k in items.indices { items[k].manualOrder = k }; deck.profiles = items; persist()
    }
    func reorderManually(moving movingID: UUID, before beforeID: UUID?, visibleIDs: [UUID]) {
        guard order == .manual else {
            errorMessage = "Choose Manual order before dragging profiles. Temporary sorts do not change the saved order."
            return
        }
        guard let reordered = DeckLogic.manualReordering(deck.profiles, moving: movingID, before: beforeID, visibleIDs: visibleIDs) else {
            errorMessage = "That profile order changed before the drag completed. Refresh the list and try again."
            return
        }
        guard reordered != deck.profiles else { return }
        deck.profiles = reordered
        persist()
    }
}
