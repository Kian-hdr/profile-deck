import Foundation

extension AppModel {
    func processVersionRequests() async {
        guard registryLoaded, storageAvailable, !isDemo, !isPreparingToQuit, !drainingVersionRequests else { return }
        drainingVersionRequests = true
        beginUpdateWork()
        defer { drainingVersionRequests = false; endUpdateWork() }
        let queue = ClientVersionRequests(managerDirectory: storageDirectory)
        while !isPreparingToQuit {
            let request: ClientVersionRequest
            do { guard let next = try queue.claimNext() else { return }; request = next }
            catch { report(error); return }
            do {
                guard deck.profiles.contains(where: { $0.id == request.callerID && $0.localThreadLinksEnabled != false }) else {
                    throw DeckError.message("The originating profile is no longer registered for local operations.")
                }
                try request.validateFields()
                let (detail, profileID) = try await executeManagerRequest(request)
                try queue.finish(request, succeeded: true, detail: detail, profileID: profileID)
            } catch {
                try? queue.finish(request, succeeded: false, detail: error.localizedDescription)
            }
        }
    }

    // The queue is authenticated before this entry point. Every mutation uses the
    // in-process model and verifies its saved or observed outcome before receipt.
    private func executeManagerRequest(_ request: ClientVersionRequest) async throws -> (String, UUID?) {
        try requireLiveOperation()
        let fields = request.fields
        switch request.action {
        case .create:
            guard let name = request.name else { throw DeckError.message("Choose a profile name.") }
            let version = request.versionID ?? "latest"
            let adopt = fields["adoptExisting"] == "true"
            guard adopt ? (version == "latest" && fields["homePath"]?.hasPrefix("/") == true && fields["dataPath"]?.hasPrefix("/") == true) :
                    (fields["homePath"] == nil && fields["dataPath"] == nil) else {
                throw DeckError.message("Choose explicit existing home and data folders only when adopting Latest.")
            }
            let profile = try await addProfile(name: name, authMode: fields["authMode"] == "apiKey" ? .apiKey : .subscription,
                homePath: fields["homePath"] ?? "", dataPath: fields["dataPath"] ?? "", adoptExisting: adopt,
                color: fields["color"] ?? "blue", startAtLogin: fields["startAtLogin"] == "true",
                automaticSharing: fields["automaticSharing"] != "false", clientVersionID: version == "latest" ? nil : version)
            guard let saved = try await readSavedRegistry(), saved.profiles.contains(where: { $0.id == profile.id && $0.homePath == profile.homePath && $0.dataPath == profile.dataPath }) else {
                throw DeckError.message("The saved profile registration could not be verified.")
            }
            return (adopt ? "Registered the existing folders without moving or deleting their data." : "Created and verified an isolated profile. Open it to start the client.", profile.id)
        case .select:
            let profile = try requestProfile(request)
            guard let selected = request.versionID else { throw DeckError.message("Choose a version.") }
            try await selectVersion(for: profile.id, retainedID: selected == "latest" ? nil : selected)
            return ("Version selection saved. It applies when the profile next opens after a normal close.", profile.id)
        case .open, .quit, .probe, .activate, .restart:
            let profile = try requestProfile(request)
            guard processState(for: profile.id)?.isTransitioning != true else { throw DeckError.message("Wait for the current profile operation to finish.") }
            switch request.action {
            case .open:
                open(profile)
                try await waitForVersionOperation(profile, state: .open)
                return ("The native client is running with verified profile paths.", profile.id)
            case .quit:
                guard profile.id != request.callerID else { throw DeckError.message("Quit the originating profile using the native manager so the request can deliver its receipt.") }
                guard (await native.inspect(profile: profile)).state == .open else { throw DeckError.message("The profile is not verified running.") }
                requestQuit(profile)
                try await waitForVersionOperation(profile, state: .closed)
                return ("The verified client exited normally.", profile.id)
            case .probe:
                return (try await probeClientVersion(profile), profile.id)
            case .activate:
                selectedProfileID = profile.id
                let inspected = await native.inspect(profile: profile)
                if inspected.state == .closed {
                    open(profile)
                    try await waitForVersionOperation(profile, state: .open)
                } else {
                    guard inspected.state == .open else { throw DeckError.message("The native profile state is not verified.") }
                    do { try await native.focus(profile: profile, userInitiated: true) }
                    catch is WindowAccessibilityError {
                        runtime[profile.id] = await native.inspect(profile: profile)
                        guard runtime[profile.id]?.state == .open else { throw DeckError.message("The native profile is no longer verified running.") }
                        _ = try await persistManagerRequest()
                        return ("Verified process activation; exact window arrival remains unavailable without Accessibility permission.", profile.id)
                    }
                    runtime[profile.id] = await native.inspect(profile: profile)
                    guard runtime[profile.id]?.state == .open else { throw DeckError.message("The native profile is no longer verified running.") }
                }
                _ = try await persistManagerRequest()
                return ("Activated the verified native profile.", profile.id)
            case .restart:
                guard profile.id != request.callerID else { throw DeckError.message("Restart the originating profile using the native manager so the request can deliver its receipt.") }
                guard let selected = profile.pendingClientVersion else { throw DeckError.message("Choose a different version before restarting.") }
                let inspected = await native.inspect(profile: profile)
                if inspected.state == .open {
                    requestQuit(profile)
                    try await waitForVersionOperation(profile, state: .closed)
                    for _ in 0..<50 where processState(for: profile.id) == .closing { try await Task.sleep(for: .milliseconds(100)) }
                } else { guard inspected.state == .closed else { throw DeckError.message("The native profile state is not verified.") } }
                let current = try requestProfile(request)
                guard current.pendingClientVersion == profile.pendingClientVersion, current.canonicalHome == profile.canonicalHome,
                      current.canonicalData == profile.canonicalData, processState(for: current.id)?.isTransitioning != true else {
                    throw DeckError.message("The profile changed before it could reopen.")
                }
                open(current)
                try await waitForVersionOperation(current, state: .open)
                guard let applied = deck.profiles.first(where: { $0.id == profile.id }), applied.pendingClientVersion == nil,
                      applied.clientVersionID == (selected == "latest" ? nil : selected) else {
                    throw DeckError.message("The selected version was not verified applied.")
                }
                return ("The native client reopened with the selected version and verified profile paths.", profile.id)
            default: throw DeckError.message("Invalid lifecycle request.")
            }
        case .editProfile:
            var profile = try requestProfile(request)
            guard !fields.isEmpty else { throw DeckError.message("Choose at least one profile setting.") }
            if let name = fields["name"] { profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let color = fields["color"] { profile.color = color }
            if let value = fields["automaticSharing"] { profile.automaticSharing = value == "true" }
            if let value = fields["startAtLogin"] { profile.startAtLogin = value == "true" }
            if let value = fields["favorite"] { profile.favorite = value == "true" }
            if let value = fields["hidden"] { profile.hidden = value == "true" }
            if let value = fields["tabVisible"] { profile.tabVisible = value == "true" }
            if let value = fields["muted"] { profile.muted = value == "true" }
            if let value = fields["showMenuUsage"] { profile.showMenuUsage = value == "true" }
            try DeckLogic.validateProfile(profile, against: deck.profiles)
            update(profile)
            if let visible = fields["nativeMenuBarIconVisible"] { setNativeMenuBarIcon(visible == "true", for: profile.id) }
            let saved = try await persistManagerRequest()
            guard let verified = saved.profiles.first(where: { $0.id == profile.id }),
                  verified.name == profile.name, verified.color == profile.color,
                  verified.automaticSharing == profile.automaticSharing, verified.startAtLogin == profile.startAtLogin,
                  verified.favorite == profile.favorite, verified.hidden == profile.hidden, verified.tabVisible == profile.tabVisible,
                  verified.muted == profile.muted, verified.showMenuUsage == profile.showMenuUsage,
                  fields["nativeMenuBarIconVisible"].map({ verified.nativeMenuBarIconVisible == ($0 == "true") }) ?? true else {
                throw DeckError.message("The requested profile settings could not be verified saved.")
            }
            return ("Profile settings saved and verified. Native menu bar preference changes may wait for a normal close.", profile.id)
        case .reorderProfile:
            let profile = try requestProfile(request)
            let ids = DeckLogic.manuallyOrdered(deck.profiles.filter { $0.localThreadLinksEnabled != false }).map(\.id)
            let before = fields["beforeProfileID"].flatMap(UUID.init(uuidString:))
            guard before.map({ ids.contains($0) }) ?? true else { throw DeckError.message("The destination profile is unavailable.") }
            guard var expected = DeckLogic.manualReordering(deck.profiles, moving: profile.id, before: before, visibleIDs: ids) else {
                throw DeckError.message("The profile order is no longer valid.")
            }
            order = .manual
            reorderManually(moving: profile.id, before: before, visibleIDs: ids)
            expected = DeckLogic.manuallyOrdered(expected)
            let saved = try await persistManagerRequest()
            guard DeckLogic.manuallyOrdered(saved.profiles).map(\.id) == expected.map(\.id) else {
                throw DeckError.message("The saved profile order could not be verified.")
            }
            return ("Profile order saved and verified.", profile.id)
        case .reorderVersion:
            await refreshClientBuilds()
            guard let id = request.versionID, clientBuilds.contains(where: { $0.id == id }) else { throw DeckError.message("The installed version is unavailable.") }
            let before = fields["beforeVersionID"]
            var expected = clientBuilds.map(\.id)
            guard before.map({ expected.contains($0) }) ?? true else { throw DeckError.message("The destination version is unavailable.") }
            if id != before {
                expected.removeAll { $0 == id }
                expected.insert(id, at: before.flatMap { expected.firstIndex(of: $0) } ?? expected.endIndex)
                reorderClientVersions(moving: id, before: before)
            }
            await clientVersionOrderTask?.value
            let library = clientVersionLibrary
            let actual = try await Task.detached { try library.list().map(\.id) }.value
            guard actual == expected else { throw DeckError.message("The saved version order could not be verified.") }
            return ("Installed version order saved and verified.", nil)
        case .removeProfile:
            let profile = try requestProfile(request)
            guard fields["confirmed"] == "true", profile.id != request.callerID else {
                throw DeckError.message("Explicit confirmation and a different originating profile are required to remove a registration.")
            }
            guard processState(for: profile.id)?.isTransitioning != true, (await native.inspect(profile: profile)).state == .closed else {
                throw DeckError.message("Close and verify the profile before unregistering it.")
            }
            remove(profile)
            guard !deck.profiles.contains(where: { $0.id == profile.id }) else { throw DeckError.message("The profile could not be unregistered. It may still own shared memory or be in use.") }
            let saved = try await persistManagerRequest(removed: [profile.id])
            guard !saved.profiles.contains(where: { $0.id == profile.id }) else { throw DeckError.message("The registry removal could not be verified.") }
            return ("Registration removed and verified. Profile folders and native history were not deleted.", profile.id)
        case .refresh:
            guard !refreshing, !refreshingRuntime else { throw DeckError.message("A refresh is already running. Try again when it finishes.") }
            usageChecks.removeAll()
            await refreshRuntime()
            await refresh()
            await refreshClientBuilds()
            await refreshIntegrations()
            _ = try await persistManagerRequest()
            return ("Manager refresh completed. Individual source availability is reported by the manager.", nil)
        case .updateSettings:
            guard !fields.isEmpty else { throw DeckError.message("Choose at least one manager setting.") }
            var settings = deck.settings
            if let value = fields["appearance"] { settings.appearance = value }
            if let value = fields["namedDockCopies"] { settings.namedDockCopies = value == "true" }
            if let value = fields["highContrastDark"] { settings.highContrastDark = value == "true" }
            if let value = fields["showFloatingTabs"] { settings.showFloatingTabs = value == "true" }
            if let value = fields["completionAlerts"] { settings.completionAlerts = value == "true" }
            if let value = fields["inputAlerts"] { settings.inputAlerts = value == "true" }
            if let value = fields["failureAlerts"] { settings.failureAlerts = value == "true" }
            if let value = fields["usageAlerts"] { settings.usageAlerts = value == "true" }
            if let value = fields["sound"] { settings.sound = value == "true" }
            if let value = fields["warningThreshold"].flatMap(Int.init) { settings.warningThreshold = value }
            if let value = fields["criticalThreshold"].flatMap(Int.init) { settings.criticalThreshold = value }
            if let value = fields["refreshSeconds"].flatMap(Int.init) { settings.refreshSeconds = value }
            if let text = fields["shortcutKeyCode"] {
                guard let value = UInt32(text), value <= 127, value != 53 else { throw DeckError.message("Invalid global shortcut key code.") }
                settings.shortcutKeyCode = value
            }
            if let text = fields["shortcutModifiers"] {
                let accepted: UInt32 = 256 | 512 | 2048 | 4096
                guard let value = UInt32(text), value & ~accepted == 0, value & (256 | 2048 | 4096) != 0 else {
                    throw DeckError.message("Include Control, Option or Command in the global shortcut.")
                }
                settings.shortcutModifiers = value
            }
            guard (1...98).contains(settings.warningThreshold), ((settings.warningThreshold + 1)...99).contains(settings.criticalThreshold),
                  (30...900).contains(settings.refreshSeconds) else { throw DeckError.message("Use valid warning/critical thresholds and a 30–900 second refresh interval.") }
            updateSettings(settings)
            let saved = try await persistManagerRequest()
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
            guard try encoder.encode(saved.settings) == encoder.encode(settings) else { throw DeckError.message("The manager settings could not be verified saved.") }
            return ("Manager settings saved and verified.", nil)
        case .refreshBilling:
            let profile = try requestProfile(request)
            guard profile.authMode == .apiKey || profile.verifiedAuthMode == .apiKey else { throw DeckError.message("Choose a registered API profile.") }
            guard !refreshing, !billingConnectionOperations.contains(profile.id) else { throw DeckError.message("A billing or usage update is in progress.") }
            let started = Date()
            usageChecks[profile.id] = nil
            await refresh()
            _ = try await persistManagerRequest()
            let spend = deck.usage.first(where: { $0.profileID == profile.id })?.apiSpend
            let now = Date()
            if !hasOpenAIBilling(profileID: profile.id) {
                let observed = spend.map { $0.currentMonth(at: now) != nil || $0.currentCredit(at: now) != nil } ?? false
                return (observed ? "No Costs credential is connected. A recent independent dashboard observation is available." : "No Costs credential is connected and no current dashboard observation is available.", profile.id)
            }
            let fresh = spend.map { $0.fetchedAt >= started && $0.providerCostsFresh(at: now) && ($0.currentToday(at: now) != nil || $0.currentMonth(at: now) != nil) } ?? false
            return (fresh ? "Billing refresh completed with current independent OpenAI Costs readings." : "Billing refresh completed, but a new verified Costs API reading is unavailable.", profile.id)
        case .disconnectBilling:
            let profile = try requestProfile(request)
            try await disconnectOpenAIBilling(profileID: profile.id)
            guard !hasOpenAIBilling(profileID: profile.id) else { throw DeckError.message("The billing credential removal could not be verified.") }
            _ = try await persistManagerRequest()
            return ("OpenAI Costs credential removed from this profile. Codex sign-in was preserved.", profile.id)
        case .resetFloatingTabs:
            guard deck.settings.showFloatingTabs else { throw DeckError.message("Floating profile tabs are disabled.") }
            NotificationCenter.default.post(name: .deckResetTabs, object: nil)
            return ("Reset position request dispatched to the floating tabs controller.", nil)
        case .setLaunchAtLogin:
            guard let enabled = fields["enabled"], loginItemReady else { throw DeckError.message("Login item settings are not ready or enabled is missing.") }
            setLaunchAtLogin(enabled == "true")
            let saved = try await persistManagerRequest()
            guard saved.settings.launchAtLogin == (enabled == "true") else { throw DeckError.message("macOS did not confirm the requested login item setting.") }
            if enabled == "true", loginItemStatus == .requiresApproval {
                return ("Launch at login registered; macOS requires user approval in Login Items.", nil)
            }
            guard enabled == "true" ? loginItemStatus == .enabled : loginItemStatus == .notRegistered else {
                throw DeckError.message("The login item state could not be verified.")
            }
            return ("Launch at login preference saved and system status verified.", nil)
        case .setAllNativeMenuBarIcons:
            guard let enabled = fields["enabled"] else { throw DeckError.message("Choose a menu bar icon preference.") }
            let ids = deck.profiles.filter { $0.localThreadLinksEnabled != false }.map(\.id)
            for id in ids { setNativeMenuBarIcon(enabled == "true", for: id) }
            let saved = try await persistManagerRequest()
            guard ids.allSatisfy({ id in saved.profiles.first(where: { $0.id == id })?.nativeMenuBarIconVisible == (enabled == "true") }) else {
                throw DeckError.message("The menu bar preferences could not be verified saved.")
            }
            return ("Native menu bar icon preferences saved for enabled profiles. Application may wait for normal close.", nil)
        case .billingStatus:
            let profile = try requestProfile(request)
            let connected = hasOpenAIBilling(profileID: profile.id)
            let spend = deck.usage.first(where: { $0.profileID == profile.id })?.apiSpend
            let now = Date()
            let today = spend?.currentToday(at: now) != nil
            let month = spend?.currentMonth(at: now) != nil
            let credit = spend?.currentCredit(at: now) != nil
            let connection = connected ? "A per-profile OpenAI billing credential is connected." : "No per-profile Costs credential is connected. Connect billing securely in Edit."
            return ("\(connection) Current verified readings: today \(today ? "available" : "unavailable"), month \(month ? "available" : "unavailable"), wallet \(credit ? "available" : "unavailable"). Dashboard observations are independent of Costs credentials.", profile.id)
        case .editInUI:
            let profile = try requestProfile(request)
            guard !SoftwareUpdateStore.hasOpenEditor(), requestedEditorProfileID == nil else {
                throw DeckError.message("Close the existing Profile Deck editor first.")
            }
            section = .profiles
            requestedEditorProfileID = profile.id
            NotificationCenter.default.post(name: .deckShowManager, object: nil)
            return ("Requested the native profile editor. Enter credentials and confirm any OS permission prompts yourself.", profile.id)
        case .showManager:
            NotificationCenter.default.post(name: .deckShowManager, object: nil)
            return ("Requested presentation of the native manager window.", nil)
        case .showSwitcher:
            guard !SoftwareUpdateStore.hasOpenEditor() else { throw DeckError.message("Close the active native editor first.") }
            NotificationCenter.default.post(name: .deckShowSwitcher, object: nil)
            return ("Requested presentation of the native quick switcher.", nil)
        }
    }

    private func requestProfile(_ request: ClientVersionRequest) throws -> Profile {
        guard let profile = deck.profiles.first(where: { $0.id == request.profileID && $0.localThreadLinksEnabled != false }) else {
            throw DeckError.message("The target profile is unavailable.")
        }
        return profile
    }

    private func persistManagerRequest(removed: Set<UUID> = []) async throws -> PersistedDeck {
        try requireLiveOperation()
        try await saveRegistry(allowedRemovedProfileIDs: removed)
        guard let saved = try await readSavedRegistry() else { throw DeckError.message("The manager registry could not be verified.") }
        return saved
    }

    func waitForVersionOperation(_ profile: Profile, state: ProcessState) async throws {
        for _ in 0..<150 {
            try await Task.sleep(for: .milliseconds(200))
            guard !isPreparingToQuit else { throw DeckError.message("The manager is shutting down.") }
            guard let current = deck.profiles.first(where: { $0.id == profile.id }),
                  current.canonicalHome == profile.canonicalHome, current.canonicalData == profile.canonicalData else {
                throw DeckError.message("The profile changed while verifying native process state.")
            }
            let snapshot = await native.inspect(profile: current)
            if snapshot.state == state {
                if state == .open, snapshot.clientVersionMatches == false { throw DeckError.message(snapshot.detail) }
                return
            }
            if snapshot.state == .unknown { throw DeckError.message(snapshot.detail) }
        }
        throw DeckError.message("The requested native process state was not verified. Inspect the client before retrying.")
    }
}
