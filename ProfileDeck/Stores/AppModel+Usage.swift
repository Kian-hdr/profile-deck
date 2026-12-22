import Foundation

extension AppModel {
    func startUsageMonitoring() {
        guard !isPreparingToQuit, monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                let seconds = max(30, self?.deck.settings.refreshSeconds ?? 60)
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                guard let self else { return }
                await refresh()
            }
        }
    }

    func refresh() async {
        guard !refreshing, !isDemo, !isPreparingToQuit else { return }; refreshing = true
        defer { refreshing = false }
        var usageChanged = false
        for profile in deck.profiles {
            guard !Task.isCancelled else { return }
            guard !opening.contains(profile.id) else { continue }
            let processState = runtime[profile.id]?.state
            // Short-lived account readers never observe or resume native tasks.
            if usageChecks[profile.id].map({ $0.next <= Date() }) ?? true {
                if billingConnectionOperations.contains(profile.id) { continue }
                let billingRevision = billingConnectionRevisions[profile.id, default: 0]
                usageReadingProfileID = profile.id
                let value = await native.usage(profile: profile)
                usageReadingProfileID = nil
                guard !Task.isCancelled, !isPreparingToQuit else { return }
                // A profile or its billing credential may change during an
                // asynchronous read. Never publish an obsolete account result.
                guard let profileIndex = deck.profiles.firstIndex(where: { $0.id == profile.id }),
                      deck.profiles[profileIndex].canonicalHome == profile.canonicalHome,
                      deck.profiles[profileIndex].canonicalData == profile.canonicalData,
                      deck.profiles[profileIndex].appPath == profile.appPath,
                      deck.profiles[profileIndex].authMode == profile.authMode,
                      billingConnectionRevisions[profile.id, default: 0] == billingRevision else { continue }
                let failures = value.error == nil ? 0 : min(4, (usageChecks[profile.id]?.failures ?? 0) + 1)
                let retryDelay = min(900, 60 * pow(2, Double(failures)))
                // Closed accounts can be read through the short-lived account helper.
                // Poll them less often so keeping the deck open does not spawn a helper every minute.
                usageChecks[profile.id] = (Date().addingTimeInterval(processState == .open ? retryDelay : max(300, retryDelay)), failures)
                usageChanged = true
                if let mode = value.observedAuthMode {
                    deck.profiles[profileIndex].verifiedAuthMode = mode
                    deck.profiles[profileIndex].observedAccount = value.accountLabel
                    deck.profiles[profileIndex].identityCheckedAt = value.observedAt
                }
                if let index = deck.usage.firstIndex(where: { $0.profileID == profile.id }) {
                    // Keep the last successful reading dated when offline, never relabel it as fresh.
                    let previous = deck.usage[index]
                    let sameSource = previous.apiSpend.map { $0.sourceID == value.resolvedBillingSourceID }
                        ?? (value.observedAuthMode == previous.observedAuthMode && value.accountLabel == previous.accountLabel)
                    if value.error != nil, value.windows.isEmpty, value.apiSpend == nil, sameSource {
                        var cached = previous; cached.error = value.error
                        deck.usage[index] = cached
                    } else { deck.usage[index] = value }
                } else { deck.usage.append(value) }
            }
            if let snapshot = runtime[profile.id] { publishRuntime(snapshot) }
        }
        processNotifications()
        if usageChanged { persist() }
    }

    func refreshAfterClockChange() async {
        usageChecks.removeAll()
        await refresh()
    }
    func hasOpenAIBilling(profileID: UUID) -> Bool {
        openAIBillingProfiles.contains(profileID)
    }

    func connectOpenAIBilling(profileID: UUID, key: String) async throws {
        try requireLiveOperation()
        guard let profile = deck.profiles.first(where: { $0.id == profileID }),
              profile.authMode == .apiKey || profile.verifiedAuthMode == .apiKey else {
            throw DeckError.message("Connect OpenAI billing only for a registered API profile.")
        }
        guard billingConnectionOperations.insert(profileID).inserted else { throw DeckError.message("A billing connection change is already running.") }
        beginUpdateWork()
        defer { billingConnectionOperations.remove(profileID); endUpdateWork() }
        billingConnectionRevisions[profileID, default: 0] += 1
        let spend = try await OpenAIOrganizationBilling.connect(profileID: profileID, sourceName: profile.name, key: key)
        guard let active = deck.profiles.first(where: { $0.id == profileID }),
              active.canonicalHome == profile.canonicalHome, active.canonicalData == profile.canonicalData,
              active.authMode == profile.authMode else {
            try OpenAIOrganizationBilling.removeCredential(profileID: profileID)
            throw DeckError.message("The profile changed while billing was connecting. Connect it again.")
        }
        deck.usage.removeAll { $0.profileID == profileID }
        setBillingConnected(true, for: profileID)
        deck.usage.append(UsageSnapshot(profileID: profileID, observedAt: spend.fetchedAt, source: "OpenAI Costs API", observedAuthMode: .apiKey, apiSpend: spend, resolvedBillingSourceID: spend.sourceID))
        usageChecks[profileID] = (Date().addingTimeInterval(300), 0)
        persist()
    }

    /// Preserve the synchronous invalidation ordering used when a profile is
    /// edited or unregistered. A failed credential removal leaves its state intact.
    func removeBillingCredentialIfConnected(profileID: UUID) throws {
        guard hasOpenAIBilling(profileID: profileID) else { return }
        try OpenAIOrganizationBilling.removeCredential(profileID: profileID)
        setBillingConnected(false, for: profileID)
        billingConnectionRevisions[profileID, default: 0] += 1
    }

    func disconnectOpenAIBilling(profileID: UUID) async throws {
        try requireLiveOperation()
        guard billingConnectionOperations.insert(profileID).inserted else { throw DeckError.message("A billing connection change is already running.") }
        beginUpdateWork()
        defer { billingConnectionOperations.remove(profileID); endUpdateWork() }
        billingConnectionRevisions[profileID, default: 0] += 1
        try await Task.detached { try OpenAIOrganizationBilling.removeCredential(profileID: profileID) }.value
        setBillingConnected(false, for: profileID)
        deck.usage.removeAll { $0.profileID == profileID && $0.apiSpend != nil }
        usageChecks[profileID] = nil
        persist()
    }

    func loginAPI(_ profile: Profile, key: String) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { try await native.loginAPI(profile: profile, key: key); let identity = try await native.verifyAccount(profile: profile); var p=profile; p.observedAccount=identity.0; p.verifiedAuthMode=identity.1; p.identityCheckedAt=Date(); update(p) } catch { report(error) } } }
    func verifyIdentity(_ profile:Profile) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { let result = try await native.verifyAccount(profile:profile); var p=profile; p.observedAccount=result.0; p.verifiedAuthMode=result.1; p.identityCheckedAt=Date(); update(p) } catch { report(error) } } }

    private func processNotifications() {
        guard deck.settings.notificationsEnabled else { return }
        for usage in deck.usage {
            guard let profile=deck.profiles.first(where:{$0.id==usage.profileID}), !profile.muted, (profile.snoozedUntil ?? .distantPast) < Date(), deck.settings.usageAlerts else { continue }
            let keys=DeckLogic.notificationKeys(snapshot:usage,settings:deck.settings)
            let unseen=keys.filter { !deck.notifications.contains($0.0) }
            guard let highest=unseen.max(by:{$0.1 < $1.1}) else { continue }
            deliverNotification(id:highest.0,keys:keys.map(\.0),title:"Usage alert",body:"\(profile.name) has reached \(highest.1)% in a reported usage window.",profileID:profile.id)
        }
        for task in deck.tasks {
            guard let p=deck.profiles.first(where:{$0.id==task.profileID}), !p.muted, (p.snoozedUntil ?? .distantPast)<Date() else { continue }
            let enabled = task.state == .completed ? deck.settings.completionAlerts : task.state == .input ? deck.settings.inputAlerts : task.state == .failed ? deck.settings.failureAlerts : false
            let key="task|\(p.id)|\(task.id)|\(task.turnID)|\(task.state.rawValue)"
            if enabled && !deck.notifications.contains(key) { deliverNotification(id:key,keys:[key],title:task.state.rawValue,body:p.name,profileID:p.id) }
        }
    }
    private func deliverNotification(id:String,keys:[String],title:String,body:String,profileID:UUID) {
        guard !deliveringNotifications.contains(id) else { return }
        deliveringNotifications.insert(id)
        Task {
            defer { deliveringNotifications.remove(id) }
            do {
                try await notifications.send(id:id,title:title,body:body,profileID:profileID,sound:deck.settings.sound)
                deck.notifications.formUnion(keys); persist()
            } catch { record("Notifications","A notification could not be delivered. Check notification permission in Settings.") }
        }
    }
}
