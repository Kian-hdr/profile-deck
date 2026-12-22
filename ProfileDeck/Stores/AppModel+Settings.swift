import Foundation

extension AppModel {
    func updateSettings(_ settings: DeckSettings) {
        guard isDemo || registryLoaded else { return }
        var proposed = settings
        proposed.refreshSeconds = min(900,max(30,settings.refreshSeconds))
        proposed.warningThreshold = min(98,max(1,settings.warningThreshold)); proposed.criticalThreshold = min(99,max(proposed.warningThreshold+1,settings.criticalThreshold))
        if isDemo { proposed.launchAtLogin = false; proposed.notificationsEnabled = false }
        if !isDemo, proposed.launchAtLogin != deck.settings.launchAtLogin {
            setLaunchAtLogin(proposed.launchAtLogin)
            proposed.launchAtLogin = deck.settings.launchAtLogin
            proposed.launchAtLoginInitialized = deck.settings.launchAtLoginInitialized
        }
        deck.settings = proposed; persist()
        NotificationCenter.default.post(name: .deckSettingsChanged, object: nil)
    }
    func initializeLoginItem(isNewInstallation: Bool) async {
        beginUpdateWork(); defer { endUpdateWork() }
        guard !isDemo, storageAvailable else { return }
        let registerDefault = LoginItemPolicy.shouldRegisterByDefault(
            isDemo: isDemo, isNewInstallation: isNewInstallation,
            initializationRecorded: deck.settings.launchAtLoginInitialized == true,
            requestedEnabled: deck.settings.launchAtLogin, status: loginItemService.status)
        if deck.settings.launchAtLoginInitialized != true {
            deck.settings.launchAtLoginInitialized = true
            // Record the one-shot decision before touching system registration.
            do { try await saveRegistry() }
            catch { markStorageFailure(error.localizedDescription); report(error); return }
        }
        loginItemReady = true
        if registerDefault { setLaunchAtLogin(true) }
        else { refreshLoginItemStatus() }
    }
    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isDemo, storageAvailable, loginItemReady else { return }
        loginItemError = nil
        deck.settings.launchAtLoginInitialized = true
        do { loginItemStatus = try loginItemService.setEnabled(enabled) }
        catch { loginItemError = error.localizedDescription; loginItemStatus = loginItemService.status }
        deck.settings.launchAtLogin = loginItemStatus == .enabled || loginItemStatus == .requiresApproval
        persist()
    }
    func refreshLoginItemStatus() {
        guard !isDemo, storageAvailable, loginItemReady else { return }
        loginItemStatus = loginItemService.status
        let registered = loginItemStatus == .enabled || loginItemStatus == .requiresApproval
        if deck.settings.launchAtLogin != registered {
            deck.settings.launchAtLogin = registered
            persist()
        }
    }
    func openLoginItemSettings() { guard !isDemo else { return }; loginItemService.openSystemSettings() }
    func enableNotifications() async { beginUpdateWork(); defer { endUpdateWork() }; guard allowLiveOperation() else { return }; do { deck.settings.notificationsEnabled = try await notifications.requestPermission(); persist() } catch { report(error) } }

    func exportConfiguration(to url:URL) async throws { beginUpdateWork(); defer { endUpdateWork() }; let value = PortableConfiguration(state:deck); try await Task.detached { let encoder=JSONEncoder(); encoder.outputFormatting=[.prettyPrinted,.sortedKeys]; try encoder.encode(value).write(to:url,options:.atomic) }.value }
    func importPreview(from url:URL) async throws -> PortableConfiguration { try await Task.detached { let values = try url.resourceValues(forKeys:[.fileSizeKey]); guard (values.fileSize ?? 0) < 5_000_000 else { throw DeckError.message("The import is too large.") }; let config = try JSONDecoder().decode(PortableConfiguration.self,from:Data(contentsOf:url)); try config.validate(); return config }.value }
    func importConfiguration(_ config:PortableConfiguration,homeRoot:String,dataRoot:String) async throws {
        beginUpdateWork(); defer { endUpdateWork() }
        try config.validate()
        guard homeRoot.hasPrefix("/"), dataRoot.hasPrefix("/") else { throw DeckError.message("Choose absolute destination folders.") }
        var proposed=deck.profiles
        for entry in config.profiles {
            let id=UUID()
            var p=Profile(id:id,name:entry.name,color:entry.color,authMode:entry.authMode,homePath:URL(fileURLWithPath:homeRoot).appendingPathComponent(id.uuidString).path,dataPath:URL(fileURLWithPath:dataRoot).appendingPathComponent(id.uuidString).path,favorite:entry.favorite)
            p.manualOrder=proposed.count; p.createdByDeck=true; try DeckLogic.validateProfile(p,against:proposed); proposed.append(p)
        }
        // Import creates registrations only. User explicitly prepares/opens each profile later.
        let imported = proposed.filter { candidate in !deck.profiles.contains(where: { $0.id == candidate.id }) }
        deck.profiles=proposed

        for entry in config.integrations where !deck.integrations.contains(where:{$0.id==entry.id && $0.profileID==nil}) { deck.integrations.append(IntegrationStatus(id:entry.id,name:entry.name,kind:entry.kind,version:entry.version,desiredEnabled:entry.enabled,detail:"Imported desired selection; setup and authorization not applied.")) }
        for p in imported { deck.transactions.append(ConfigurationTransaction(profileID:p.id,title:"Prepare imported profile",detail:"Shared sources must be prepared before first open.")) }
        persist()
    }
    func exportDiagnostics(to url:URL) async throws {
        beginUpdateWork(); defer { endUpdateWork() }
        let identity = AppIdentity()
        let text = "\(identity.name) \(identity.versionLabel)\nProfiles: \(deck.profiles.count)\nShared sources: \(deck.world.workspacePaths.count) workspace(s)\nTask observation: unavailable unless verified per native instance\n\n" + runtime.values.map { "Client \($0.appVersion ?? "unknown"): \($0.state.rawValue)" }.sorted().joined(separator:"\n") + "\n\n" + deck.diagnostics.map { "\($0.date.ISO8601Format()) [\($0.category)] \($0.message)" }.joined(separator:"\n")
        try await Task.detached { try text.write(to:url,atomically:true,encoding:.utf8) }.value
    }
}
