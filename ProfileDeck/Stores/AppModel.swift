import Foundation
import AppKit
import Observation
import OSLog

@MainActor @Observable final class AppModel {
    var deck = PersistedDeck()
    var section: AppSection = .profiles
    var requestedEditorProfileID: UUID?
    var selectedProfileID: UUID? {
        didSet {
            guard registryLoaded, !isLoading, selectedProfileID != oldValue else { return }
            deck.lastSelectedProfileID = selectedProfileID
            if activeUpdateOperations == 0 { persist() }
        }
    }
    var search = ""
    var order: ProfileOrder = .manual
    var showHidden = false
    var isLoading = false
    var errorMessage: String? { didSet { errorOffersAccessibility = false } }
    var errorOffersAccessibility = false
    var runtime: [UUID:RuntimeSnapshot] = [:]
    var pendingNativeMenuBarIconIDs: Set<UUID> = []
    var pendingLocalThreadLinkIDs: Set<UUID> = []
    var sharing: [UUID:SharedInspection] = [:]
    var candidates: [Profile] = []
    var clientBuilds: [ClientBuild] = []
    private(set) var openAIBillingProfiles: Set<UUID> = []
    @ObservationIgnored private var billingConnectionOperations: Set<UUID> = []
    @ObservationIgnored private var billingConnectionRevisions: [UUID: UInt64] = [:]
    @ObservationIgnored private var clientVersionOrderTask: Task<Void, Never>?
    @ObservationIgnored private var pendingClientVersionOrder: [String]?
    @ObservationIgnored private var clientVersionOrderRevision = 0
    var recentClientVersions: [String] = []
    var versionProbeResults: [UUID: String] = [:]
    @ObservationIgnored private var drainingVersionRequests = false
    var clientVersionLibrary: ClientVersionLibrary { ClientVersionLibrary(managerDirectory: storageDirectory) }
    var shortcutError: String?
    var loginItemStatus: LoginItemStatus = .notRegistered
    var loginItemError: String?
    let isDemo: Bool
    @ObservationIgnored private var managerLock: ManagerInstanceLock?
    @ObservationIgnored private let storageDirectory: URL
    private(set) var storageFailure: String?
    @ObservationIgnored private let store: DeckStore
    @ObservationIgnored private let loginItemService: any LoginItemServicing
    @ObservationIgnored private var loginItemReady = false
    @ObservationIgnored private let native = NativeAdapter()
    @ObservationIgnored private let nativeMenuBarIcons = NativeMenuBarIconPreference()
    @ObservationIgnored private let shared = SharingService()
    @ObservationIgnored private let portableProjects = PortableProjectSync()
    @ObservationIgnored private var portableSyncingProfiles: Set<UUID> = []
    private(set) var portableSyncStatus: [UUID: String] = [:]
    @ObservationIgnored private let integrations = IntegrationService()
    @ObservationIgnored private let provisioning: CapabilityProvisioning
    @ObservationIgnored private var capabilityTask: Task<Void, Never>?
    @ObservationIgnored private var capabilityTimer: Task<Void, Never>?
    @ObservationIgnored private var capabilityProfileID: UUID?
    @ObservationIgnored private var capabilityChecks: [UUID: (next: Date, failures: Int)] = [:]
    @ObservationIgnored private var capabilitySourceVersion: String?
    @ObservationIgnored private var refreshingRuntime = false
    @ObservationIgnored private var completedStartupDiscovery = false
    @ObservationIgnored private var monitor: Task<Void,Never>?
    @ObservationIgnored private var runtimeMonitor: Task<Void,Never>?
    @ObservationIgnored private var runtimeRecheck: Task<Void,Never>?
    @ObservationIgnored private var runtimeMaintenance: Task<Void,Never>?
    @ObservationIgnored private var nativeLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var startup: Task<Void,Never>?
    @ObservationIgnored private var bootstrapTask: Task<Void,Never>?
    @ObservationIgnored private var monitoringEnabled = true
    private(set) var registryLoaded = false
    private(set) var isPreparingToQuit = false
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var usageReadingProfileID: UUID?
    @ObservationIgnored private var usageChecks: [UUID: (next: Date, failures: Int)] = [:]
    @ObservationIgnored private var configuringLocalThreadLinks: Set<UUID> = []
    @ObservationIgnored private var attemptedLocalThreadLinks: Set<UUID> = []
    private(set) var opening: Set<UUID> = []
    private(set) var closing: Set<UUID> = []
    private(set) var forceQuitOffer: (profile: Profile, identity: NativeProcessIdentity)?
    private var activeUpdateOperations = 0
    @ObservationIgnored private var deliveringNotifications: Set<String> = []
    @ObservationIgnored let notifications = NotificationService()
    var visibleProfiles: [Profile] { DeckLogic.sorted(deck.profiles, query: search, order: order, showHidden: showHidden, tasks: deck.tasks, usage: deck.usage) }
    var selectedProfile: Profile? { deck.profiles.first { $0.id == selectedProfileID } }
    var storageAvailable: Bool { canSave }
    // Only companion-owned operations block replacement. Native provider tasks
    // continue independently and must never prevent or be stopped by an update.
    var hasActiveUpdateWork: Bool { isLoading || !opening.isEmpty || !closing.isEmpty || activeUpdateOperations > 0 }
    func processState(for id: UUID) -> ProcessState? {
        if closing.contains(id) { return .closing }
        if opening.contains(id) { return .launching }
        return runtime[id]?.state
    }
    func beginUpdateWork() { activeUpdateOperations += 1 }
    func endUpdateWork() {
        precondition(activeUpdateOperations > 0, "Unbalanced update operation")
        activeUpdateOperations -= 1
    }
    init(directory: URL? = nil, demo: Bool = CommandLine.arguments.contains("--demo") || ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("XCTest") }) || CommandLine.arguments.contains(where: { $0.contains(".xctest") }), loginItemService: (any LoginItemServicing)? = nil) {
        isDemo = demo
        self.loginItemService = loginItemService ?? SystemLoginItemService()
        let base = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(demo ? "Profile Deck Demo" : "Profile Deck")
        storageDirectory = base
        store = DeckStore(directory: base)
        provisioning = CapabilityProvisioning(directory: base)
    }
    func bootstrap(startMonitoring: Bool = true) async {
        // App launch and the manager scene can arrive in either order.
        if let bootstrapTask { await bootstrapTask.value; return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.bootstrapOnce(startMonitoring: startMonitoring)
        }
        bootstrapTask = task
        await task.value
    }
    private func bootstrapOnce(startMonitoring: Bool) async {
        monitoringEnabled = startMonitoring
        isLoading = true
        defer { isLoading = false }
        if isDemo { deck = DemoData.make(); deck.settings.launchAtLogin = false; selectedProfileID = deck.profiles.first?.id; for p in deck.profiles { runtime[p.id] = RuntimeSnapshot(profileID: p.id, state: .closed, appVersion: "Demo", detail: "Illustrative profile; no native account connected") }; registryLoaded = true; return }
        do { try acquireManagerStorage() }
        catch { report(error); return }
        guard canSave else { return }
        var isNewInstallation = true
        do { if let saved = try await store.load() { deck = saved; isNewInstallation = false }; registryLoaded = true }
        catch { canSave = false; storageFailure = error.localizedDescription; report(error); return }
        if !startMonitoring {
            selectedProfileID = deck.profiles.first(where: { $0.id == deck.lastSelectedProfileID })?.id ?? deck.profiles.first?.id
            return
        }
        // Retire name-matched legacy billing cache and retain only snapshots
        // from the new, explicitly connected per-profile OpenAI Costs reader.
        for index in deck.profiles.indices { deck.profiles[index].billingSourceID = nil }
        let billingIDs = deck.profiles.map(\.id)
        openAIBillingProfiles = await Task.detached(priority: .utility) {
            Set(billingIDs.filter { OpenAIOrganizationBilling.hasCredential(profileID: $0) })
        }.value
        deck.usage.removeAll { snapshot in
            guard let spend = snapshot.apiSpend else { return false }
            guard spend.sourceID == OpenAIOrganizationBilling.sourceID(profileID: snapshot.profileID), spend.independentCostsSource == true else { return true }
            // An independent dashboard-only observation may still be valid
            // while automatic Costs access has not been connected.
            return !openAIBillingProfiles.contains(snapshot.profileID) && spend.providerConnectionConfirmed == true
        }
        selectedProfileID = deck.profiles.first(where: { $0.id == deck.lastSelectedProfileID })?.id ?? deck.profiles.first?.id
        // The owner requested cross-instance links for existing registrations.
        // Running clients retain their current tools until they close normally.
        for index in deck.profiles.indices where deck.profiles[index].localThreadLinksEnabled == nil {
            deck.profiles[index].localThreadLinksEnabled = true
        }
        if let bridge = Bundle.main.resourceURL?.appendingPathComponent("ProfileDeckThreadBridge"),
           FileManager.default.isExecutableFile(atPath: bridge.path) {
            pendingLocalThreadLinkIDs = Set(deck.profiles.filter { $0.localThreadLinksEnabled == true }.map(\.id))
        }
        await refreshClientBuilds()
        startCapabilityMonitoring()
        let newInstall = isNewInstallation
        startup = Task { [weak self] in
            guard let self else { return }
            restorePendingNativeSettings()
            await refreshRuntime()
            guard !Task.isCancelled else { return }
            startRuntimeMonitoring()
            let openCount = runtime.values.filter { $0.state == .open }.count
            Logger(subsystem: "space.exlumina.profiledeck", category: "Runtime")
                .info("Startup found \(openCount, privacy: .public) running profiles out of \(self.deck.profiles.count, privacy: .public) registered")
            for profile in deck.profiles where profile.startAtLogin && runtime[profile.id]?.state == .closed {
                open(profile, userInitiated: false)
            }
            queueCapabilities()
            await initializeLoginItem(isNewInstallation: newInstall)
            persist()
            await refresh()
        }
        startUsageMonitoring()
    }

    private func startUsageMonitoring() {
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

    private func startCapabilityMonitoring() {
        guard !isPreparingToQuit, capabilityTimer == nil else { return }
        capabilityTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard let self else { return }
                queueCapabilities()
            }
        }
    }

    private func queueCapabilities() {
        guard monitoringEnabled else { return }
        guard registryLoaded, canSave, !isDemo, !isPreparingToQuit, opening.isEmpty, capabilityTask == nil else { return }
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
    private func synchronizePortableProfile(_ profile: Profile, world: SharedWorld, profiles: [Profile]) async -> Bool {
        guard profile.automaticallySharesResources else {
            portableSyncStatus[profile.id] = nil
            return true
        }
        guard profile.canonicalHome != NativeAdapter.canonical(world.sourceHome) else {
            portableSyncStatus[profile.id] = "Shared source"
            return true
        }
        guard !Task.isCancelled, profile.pendingClientVersion == nil,
              !portableSyncingProfiles.contains(profile.id),
              await native.inspect(profile: profile).state == .closed else {
            portableSyncStatus[profile.id] = "Sync when closed"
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
                portableSyncStatus[profile.id] = "Projects need review · \(result.conflicts) unresolved matches"
            }
        } catch {
            projectsComplete = false
            portableSyncStatus[profile.id] = "Project synchronization pending"
            if let reason = error as? PortableProjectSyncError { record("Synchronization", reason.localizedDescription) }
            else if let reason = error as? ProviderRPCError { record("Synchronization", reason.localizedDescription) }
        }
        if projectsComplete {
            portableSyncStatus[profile.id] = preferencesComplete ? "Projects and settings synced" : "Projects synced · Some settings pending"
        }
        return preferencesComplete && projectsComplete
    }

    private func restorePendingNativeSettings() {
        for profile in deck.profiles {
            if let desired = profile.nativeMenuBarIconVisible,
               (try? NativeMenuBarIconPreference.storedVisibility(for: profile)) != desired {
                pendingNativeMenuBarIconIDs.insert(profile.id)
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
    private func publishRuntime(_ incoming: RuntimeSnapshot) {
        var snapshot = incoming
        if let value = deck.usage.first(where: { $0.profileID == snapshot.profileID }),
           let index = snapshot.capabilities.firstIndex(where: { $0.id == "usage" }) {
            snapshot.capabilities[index] = Capability(id: "usage",
                available: value.isFresh() || value.apiSpend.map { $0.currentMonth(at: Date()) != nil || $0.currentCredit(at: Date()) != nil } == true,
                detail: value.error ?? (value.apiSpend.map { $0.providerConnectionConfirmed == true ? "Organization costs from the independent OpenAI Costs API." : "Dated independent OpenAI billing dashboard observation." } ?? "Account quota read from OpenAI."))
        }
        guard runtime[snapshot.profileID]?.hasSameDisplayState(as: snapshot) != true else { return }
        runtime[snapshot.profileID] = snapshot
    }

    /// Process state is cheap to reconcile and should not wait for account usage reads.
    func refreshRuntime() async {
        guard !isDemo, !refreshingRuntime, !isPreparingToQuit else { return }
        refreshingRuntime = true
        let profiles = deck.profiles
        let snapshots = await native.inspect(profiles: profiles)
        refreshingRuntime = false
        guard !Task.isCancelled, !isPreparingToQuit else { return }
        var needsCapabilities = false
        for (profile, snapshot) in zip(profiles, snapshots) {
            guard let current = deck.profiles.first(where: { $0.id == profile.id }),
                  current.canonicalHome == profile.canonicalHome,
                  current.canonicalData == profile.canonicalData,
                  current.appPath == profile.appPath else { continue }
            let previousState = runtime[profile.id]?.state
            publishRuntime(snapshot)
            if snapshot.state == .closed && previousState != .closed {
                attemptedLocalThreadLinks.remove(profile.id)
                capabilityChecks[profile.id] = nil
                if profile.canonicalHome == NativeAdapter.canonical(deck.world.sourceHome) {
                    capabilityChecks.removeAll()
                }
                needsCapabilities = true
            }
        }
        scheduleRuntimeMaintenance()
        if needsCapabilities { queueCapabilities() }
    }

    private func scheduleRuntimeMaintenance() {
        guard runtimeMaintenance == nil else { return }
        let ready = deck.profiles.filter { profile in
            !opening.contains(profile.id) && runtime[profile.id]?.state == .closed && (pendingNativeMenuBarIconIDs.contains(profile.id) ||
                pendingLocalThreadLinkIDs.contains(profile.id) && !attemptedLocalThreadLinks.contains(profile.id))
        }
        guard !ready.isEmpty else { return }
        runtimeMaintenance = Task { [weak self] in
            guard let self else { return }
            defer { runtimeMaintenance = nil }
            for profile in ready {
                guard !Task.isCancelled, !isPreparingToQuit else { return }
                guard !opening.contains(profile.id) else { continue }
                if pendingNativeMenuBarIconIDs.contains(profile.id) {
                    await applyNativeMenuBarIconPreference(for: profile)
                }
                if pendingLocalThreadLinkIDs.contains(profile.id), !attemptedLocalThreadLinks.contains(profile.id) {
                    await applyLocalThreadLinks(for: profile)
                }
            }
        }
    }

    func startRuntimeMonitoring() {
        guard !isPreparingToQuit, nativeLifecycleObservers.isEmpty else { return }
        completedStartupDiscovery = true
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            nativeLifecycleObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                guard let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.openai.codex" else { return }
                MainActor.assumeIsolated { self?.scheduleRuntimeRecheck() }
            })
        }
        runtimeMonitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(10)) } catch { return }
                guard let self else { return }
                await self.refreshRuntime()
            }
        }
    }
    func scheduleRuntimeRecheck() {
        guard monitoringEnabled else { return }
        guard completedStartupDiscovery, !isPreparingToQuit else { return }
        runtimeRecheck?.cancel()
        runtimeRecheck = Task { [weak self] in
            for delay in [0, 250, 1_000, 3_000] {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard !Task.isCancelled, let self else { return }
                await self.refreshRuntime()
            }
        }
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
        openAIBillingProfiles.insert(profileID)
        deck.usage.append(UsageSnapshot(profileID: profileID, observedAt: spend.fetchedAt, source: "OpenAI Costs API", observedAuthMode: .apiKey, apiSpend: spend, resolvedBillingSourceID: spend.sourceID))
        usageChecks[profileID] = (Date().addingTimeInterval(300), 0)
        persist()
    }

    func disconnectOpenAIBilling(profileID: UUID) async throws {
        try requireLiveOperation()
        guard billingConnectionOperations.insert(profileID).inserted else { throw DeckError.message("A billing connection change is already running.") }
        beginUpdateWork()
        defer { billingConnectionOperations.remove(profileID); endUpdateWork() }
        billingConnectionRevisions[profileID, default: 0] += 1
        try await Task.detached { try OpenAIOrganizationBilling.removeCredential(profileID: profileID) }.value
        openAIBillingProfiles.remove(profileID)
        deck.usage.removeAll { $0.profileID == profileID && $0.apiSpend != nil }
        usageChecks[profileID] = nil
        persist()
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
    func stopMonitoring() {
        monitor?.cancel(); startup?.cancel(); runtimeMonitor?.cancel(); runtimeRecheck?.cancel()
        capabilityTimer?.cancel(); capabilityTask?.cancel(); runtimeMaintenance?.cancel()
        monitor=nil; startup=nil; runtimeMonitor=nil; runtimeRecheck=nil; capabilityTimer=nil
        for observer in nativeLifecycleObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        nativeLifecycleObservers.removeAll()
    }
    func prepareForQuit() async throws {
        isPreparingToQuit = true
        stopMonitoring()
        let deadline = ContinuousClock.now + .seconds(60)
        while hasActiveUpdateWork {
            guard ContinuousClock.now < deadline else {
                throw DeckError.message("Profile Deck could not finish its current operation before quitting.")
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        if registryLoaded && !canSave {
            throw DeckError.message(storageFailure ?? "The profile registry could not be saved.")
        }
        try await flushForExit(releaseLock: false)
    }

    func resumeAfterCancelledQuit() {
        isPreparingToQuit = false
        guard registryLoaded, canSave, !isDemo else { return }
        startRuntimeMonitoring()
        scheduleRuntimeRecheck()
        startUsageMonitoring()
        startCapabilityMonitoring()
    }

    func flushForExit(releaseLock: Bool = true) async throws {
        guard canSave, !isDemo, registryLoaded else { return }
        defer { if releaseLock { managerLock = nil } }
        try acquireManagerStorage()
        revision += 1
        try await store.save(deck,revision:revision)
    }
    func open(_ profile: Profile, userInitiated: Bool = true, onFailure: (@MainActor () -> Void)? = nil) {
        guard !isPreparingToQuit else { return }
        guard storageAvailable else { errorMessage = "Restore the manager database before opening profiles. Existing native instances remain available independently."; onFailure?(); return }
        guard !isDemo else { errorMessage = "Demo profiles are illustrative. Open the regular app to adopt native profiles."; onFailure?(); return }
        guard processState(for: profile.id)?.isTransitioning != true else { return }
        opening.insert(profile.id)
        Task { defer { opening.remove(profile.id) }
            do {
                if let task = capabilityTask {
                    let inspected = await native.inspect(profile: profile)
                    if inspected.state == .closed || capabilityProfileID == profile.id {
                        task.cancel()
                        await task.value
                    }
                }
                if (await native.inspect(profile: profile)).state == .closed {
                    if let maintenance = runtimeMaintenance {
                        maintenance.cancel()
                        await maintenance.value
                    }
                    for _ in 0..<200 where usageReadingProfileID == profile.id {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                }
                let profile = try await applyPendingVersion(profile)
                if profile.createdByDeck, (await native.inspect(profile: profile)).state == .closed {
                    try await Self.prepareOwnedDirectories(profile)
                    do {
                        if let bootstrap = try await shared.prepareNewProfileSources(profile: profile, world: deck.world) {
                            deck.transactions.append(bootstrap); persist()
                            if bootstrap.state != .applied { portableSyncStatus[profile.id] = "Shared resources need review" }
                        }
                    } catch {
                        // Independent files are preserved, and a resource-link
                        // conflict must not prevent a native profile from opening.
                        record("Synchronization", "Shared paths require review; existing profile files were preserved.")
                    }
                }
                guard let current = deck.profiles.first(where: { $0.id == profile.id }), current.canonicalHome == profile.canonicalHome, current.canonicalData == profile.canonicalData, current.appPath == profile.appPath, current.clientVersionID == profile.clientVersionID else { throw DeckError.message("The profile changed while preparing it. Open the current profile again.") }
                if current.nativeMenuBarIconVisible != nil {
                    await applyNativeMenuBarIconPreference(for: current)
                }
                if current.localThreadLinksEnabled == true && current.localThreadBridgePath != Bundle.main.resourceURL?.appendingPathComponent("ProfileDeckThreadBridge").path {
                    for _ in 0..<300 where configuringLocalThreadLinks.contains(current.id) {
                        try await Task.sleep(for: .milliseconds(100))
                    }
                    await applyLocalThreadLinks(for: current)
                }
                // Local registration and native menu preference operations use
                // the same provider configuration lock. Finish those operations
                // before the portable metadata pass, with background reconciliation
                // deferred until this opening sequence is finished.
                if current.automaticallySharesResources, current.canonicalHome != NativeAdapter.canonical(deck.world.sourceHome),
                   (await native.inspect(profile: current)).state == .closed {
                    _ = await synchronizePortableProfile(current, world: deck.world, profiles: deck.profiles)
                }
                runtime[profile.id] = try await native.open(profile: current, userInitiated: userInitiated, namedDockCopies: deck.settings.usesNamedDockCopies)
                if let index = deck.profiles.firstIndex(where: { $0.id == profile.id }) { deck.profiles[index].lastFocused = Date(); persist() }
                selectedProfileID = profile.id
                record("Profiles", "Opened selected profile.")
            } catch is WindowAccessibilityError {
                runtime[profile.id] = await native.inspect(profile: profile)
                selectedProfileID = profile.id
            } catch is CancellationError {
                // A newer tab selection owns focus. Do not surface an obsolete
                // failure or reopen the manager over that destination.
            } catch {
                let snapshot = await native.inspect(profile: profile)
                runtime[profile.id] = snapshot
                reportOpenFailure(error, profileName: profile.name, isRunning: snapshot.state == .open)
                onFailure?()
            }
        }
    }
    func restartWithSelectedVersion(_ profile: Profile) {
        guard let current = deck.profiles.first(where: { $0.id == profile.id }), current.pendingClientVersion != nil else { activateProfile(profile); return }
        guard processState(for: profile.id)?.isTransitioning != true else { return }
        if processState(for: profile.id) != .open { open(current); return }
        requestQuit(current)
        Task {
            do {
                try await waitForVersionOperation(current, state: .closed)
                guard let updated = deck.profiles.first(where: { $0.id == current.id }), updated.pendingClientVersion == current.pendingClientVersion else { return }
                // The native quit operation owns its transition until it reconciles.
                for _ in 0..<50 where processState(for: current.id) == .closing { try await Task.sleep(for: .milliseconds(100)) }
                open(updated)
            } catch { report(error) }
        }
    }

    func activateProfile(_ profile: Profile) {
        guard !isPreparingToQuit else { return }
        guard storageAvailable, !isDemo else { return }
        guard processState(for: profile.id)?.isTransitioning != true else { return }
        selectedProfileID = profile.id
        guard let current = deck.profiles.first(where: { $0.id == profile.id }) else { return }
        let state = runtime[profile.id]?.state
        guard state == .open else { open(current); return }
        Task {
            do {
                // focus() verifies the exact process itself. A separate preflight
                // inspect duplicated that work before the activation request.
                try await native.focus(profile: current, userInitiated: true)
                runtime[current.id] = await native.inspect(profile: current)
            } catch is CancellationError {
                // A newer tab selection owns focus.
            } catch is WindowAccessibilityError {
                // The exact window cannot be identified, but the verified process
                // activation has already been confirmed.
                runtime[current.id] = await native.inspect(profile: current)
                record("Profiles", "Selected a running profile; exact window arrival remains unavailable without Accessibility.")
            } catch {
                let snapshot = await native.inspect(profile: current)
                runtime[current.id] = snapshot
                if snapshot.state == .closed { open(current); return }
                reportOpenFailure(error, profileName: current.name, isRunning: snapshot.state == .open)
            }
        }
    }
    func reportOpenFailure(_ error: Error, profileName: String, isRunning: Bool) {
        let action = isRunning ? "Could not bring \(profileName)'s window forward." : "Could not open \(profileName). Select it and choose Open profile to retry."
        report(error)
        errorMessage = "\(action) \(error.localizedDescription)"
        errorOffersAccessibility = error is WindowAccessibilityError
    }
    func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        errorMessage = nil
        if !NSWorkspace.shared.open(url) {
            errorMessage = "Open System Settings → Privacy & Security → Accessibility and enable Profile Deck, then select the account again."
        }
    }
    func focus(_ profile: Profile, windowID: Int) { guard allowLiveOperation() else { return }; Task { do { try await native.focus(profile: profile, windowID: windowID, userInitiated: true) } catch { report(error) } } }
    func requestQuit(_ profile: Profile) {
        quitProfile(profile)
    }
    func confirmForceQuit(_ profile: Profile, identity: NativeProcessIdentity) {
        dismissQuitAlert()
        quitProfile(profile, force: identity)
    }
    func dismissQuitAlert() {
        forceQuitOffer = nil
        errorMessage = nil
    }
    private func quitProfile(_ profile: Profile, force: NativeProcessIdentity? = nil) {
        guard !isDemo, !isPreparingToQuit, processState(for: profile.id)?.isTransitioning != true,
              let current = deck.profiles.first(where: { $0.id == profile.id }),
              current.canonicalHome == profile.canonicalHome, current.canonicalData == profile.canonicalData,
              current.appPath == profile.appPath else { return }
        closing.insert(profile.id)
        Task {
            defer {
                closing.remove(profile.id)
                scheduleRuntimeRecheck()
            }
            do {
                try await native.quit(profile: current, force: force)
                await refreshRuntime()
            } catch let pending as NativeQuitPending {
                report(pending)
                errorMessage = "\(current.name): \(pending.localizedDescription)"
                forceQuitOffer = (current, pending.identity)
                NotificationCenter.default.post(name: .deckShowManager, object: nil)
            } catch {
                await refreshRuntime()
                report(error)
                NotificationCenter.default.post(name: .deckShowManager, object: nil)
            }
        }
    }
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
            guard let saved = try await store.load(), saved.profiles.contains(where: { $0.id == profile.id && $0.homePath == profile.homePath && $0.dataPath == profile.dataPath }) else {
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
        revision += 1
        try await store.save(deck, revision: revision, allowedRemovedProfileIDs: removed)
        guard let saved = try await store.load() else { throw DeckError.message("The manager registry could not be verified.") }
        return saved
    }

    private func waitForVersionOperation(_ profile: Profile, state: ProcessState) async throws {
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

    func probeClientVersion(_ profile: Profile) async throws -> String {
        try requireLiveOperation()
        beginUpdateWork(); defer { endUpdateWork() }
        guard profile.createdByDeck, let versionID = profile.clientVersionID,
              let registered = deck.profiles.first(where: { $0.id == profile.id }), registered.clientVersionID == versionID,
              registered.canonicalHome == profile.canonicalHome, registered.canonicalData == profile.canonicalData,
              (await native.inspect(profile: registered)).state == .closed else {
            throw DeckError.message("Close a managed isolated retained-version profile before running its CLI probe.")
        }
        try await NativeAdapter.validateClient(profile: registered)
        guard let cli = ProviderCLI.executableURL(in: registered.appPath) else { throw DeckError.message("The selected Codex executable is unavailable.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("profile-deck-probe-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let marker = UUID().uuidString
        let result = try await ProcessRunner.run(executable: cli.path, arguments: ["--no-daemon", "-c", "approval_policy=\"never\"", "exec", "--ephemeral", "--json", "--skip-git-repo-check", "-s", "read-only", "-m", "gpt-6.2-sol", "-c", "model_reasoning_effort=\"medium\"", "-C", root.path, "Run the read-only terminal command /usr/bin/printf '%s' '\(marker)' using a tool. Return its exact output. Do not change files."], environment: ProcessRunner.profileEnvironment(home: registered.canonicalHome), timeout: 90, maximumOutputBytes: 1_048_576)
        let events = String(decoding: result.stdout, as: UTF8.self).split(separator: "\n").compactMap { line in
            try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }
        let commands = events.filter { ($0["type"] as? String) == "item.completed" }.compactMap { $0["item"] as? [String: Any] }.filter { ($0["type"] as? String) == "command_execution" }
        let confirmed = commands.contains { ($0["exit_code"] as? Int) == 0 && ($0["aggregated_output"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) == marker }
        guard result.exitCode == 0, confirmed else {
            let detail = result.exitCode == 0 ? "The CLI returned without a verified command event." : "CLI probe failed (exit \(result.exitCode)); verify the selected profile's sign-in and availability."
            versionProbeResults[profile.id] = detail
            try clientVersionLibrary.recordProbe(id: versionID, evidence: ClientVersionProbe(profileName: registered.name, passed: false, detail: detail))
            await refreshClientBuilds()
            throw DeckError.message(detail)
        }
        let detail = "Read-only CLI probe passed (GPT-6.2 Sol, Medium): a completed command event returned the expected unique output."
        versionProbeResults[profile.id] = detail
        try clientVersionLibrary.recordProbe(id: versionID, evidence: ClientVersionProbe(profileName: registered.name, passed: true, detail: detail))
        await refreshClientBuilds()
        return detail
    }

    func refreshVersionSuggestions() async {
        await refreshClientBuilds()
        if !isDemo, recentClientVersions.isEmpty {
            let recent = try? await ClientVersionLibrary.recentVersions()
            if let recent { recentClientVersions = recent }
        }
    }

    var availableClientVersions: [String] {
        Array(Set(recentClientVersions + clientBuilds.map(\.version))).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
    }

    var versionOptionLabels: [String] {
        availableClientVersions.map { version in
            if let name = clientBuilds.first(where: { $0.version == version })?.customName { return "\(name) · \(version)" }
            return version
        }
    }

    func resolveVersionChoice(_ input: String) -> String? {
        let query = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty || query.caseInsensitiveCompare("Latest") == .orderedSame { return "Latest" }
        if let alias = clientBuilds.first(where: { build in
            guard let name = build.customName else { return false }
            return name.caseInsensitiveCompare(query) == .orderedSame || "\(name) · \(build.version)".caseInsensitiveCompare(query) == .orderedSame
        }) { return alias.version }
        if (try? ClientVersionLibrary.downloadURL(version: query)) != nil { return query }
        guard query.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil else { return nil }
        return ClientVersionLibrary.suggestions(availableClientVersions, query: query).first
    }

    func selectedVersionText(for profile: Profile) -> String {
        if profile.pendingClientVersion == "latest" { return "Latest" }
        let id = profile.pendingClientVersion ?? profile.clientVersionID
        if let id, let build = clientBuilds.first(where: { $0.id == id }) { return build.version }
        if id != nil, let version = Bundle(path: profile.appPath)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String { return version }
        return "Latest"
    }

    /// Download in the background only if the chosen desktop version isn't already retained.
    func prepareVersionChoice(_ choice: String) async throws -> String? {
        if choice == "Latest" { return nil }
        let library = clientVersionLibrary
        if let stored = try library.list().first(where: { $0.version == choice }) { return stored.id }
        let installed = URL(fileURLWithPath: "/Applications/ChatGPT.app")
        if Bundle(url: installed)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == choice {
            return try await importClientBuild(installed).id
        }
        return try await downloadClientBuild(version: choice).id
    }

    func selectVersion(for profileID: UUID, retainedID: String?) async throws {
        try requireLiveOperation()
        guard let index = deck.profiles.firstIndex(where: { $0.id == profileID }), processState(for: profileID)?.isTransitioning != true else { throw DeckError.message("Wait for the profile's current open or quit operation to finish.") }
        if let retainedID { _ = try clientVersionLibrary.build(id: retainedID) }
        let selected = retainedID ?? "latest"
        let current = deck.profiles[index].clientVersionID ?? "latest"
        let old = deck.profiles[index].pendingClientVersion
        deck.profiles[index].pendingClientVersion = selected == current ? nil : selected
        revision += 1
        do { try await store.save(deck, revision: revision) }
        catch { deck.profiles[index].pendingClientVersion = old; throw error }
    }

    func applyPendingVersion(_ profile: Profile) async throws -> Profile {
        guard let selection = profile.pendingClientVersion else { return profile }
        guard (await native.inspect(profile: profile)).state == .closed else { return profile }
        let path: String, pinnedID: String?
        if selection == "latest" { path = "/Applications/ChatGPT.app"; pinnedID = nil }
        else {
            let library = clientVersionLibrary
            let retained = try await Task.detached { try library.verify(id: selection) }.value
            path = retained.bundlePath; pinnedID = retained.id
        }
        // Snapshot an already-authenticated profile without transferring its credentials
        // or history to another profile. Never switch while a provider process is active.
        let recovery = try await ProfileVersionBackup.create(for: profile, selectedVersion: selection, managerDirectory: storageDirectory)
        guard let index = deck.profiles.firstIndex(where: { $0.id == profile.id }),
              deck.profiles[index].pendingClientVersion == selection, deck.profiles[index].appPath == profile.appPath else { throw DeckError.message("The profile selection changed while making its recovery copy.") }
        var updated = deck.profiles[index]
        updated.appPath = path; updated.clientVersionID = pinnedID; updated.pendingClientVersion = nil
        updated.identityCheckedAt = nil
        deck.profiles[index] = updated
        revision += 1
        do { try await store.save(deck, revision: revision) }
        catch { deck.profiles[index] = profile; throw error }
        record("Profiles", "Client version changed after verified recovery copy at \(recovery.lastPathComponent).")
        return updated
    }

    func refreshClientBuilds() async {
        guard !isDemo else { return }
        let library = clientVersionLibrary
        do {
            let loaded = try await Task.detached { try library.list() }.value
            clientBuilds = pendingClientVersionOrder.map { ClientVersionLibrary.applyingOrder($0, to: loaded) } ?? loaded
        } catch { report(error) }
    }

    /// Apply the final drop immediately in the view transaction, then serialize
    /// the independent catalog order writes. A concurrent refresh may update
    /// metadata but cannot undo the most recent local drag before it is saved.
    func reorderClientVersions(moving id: String, before next: String?) {
        var ids = clientBuilds.map(\.id)
        guard id != next, let index = ids.firstIndex(of: id), next.map({ ids.contains($0) }) ?? true else { return }
        ids.remove(at: index)
        let destination = next.flatMap { ids.firstIndex(of: $0) } ?? ids.endIndex
        ids.insert(id, at: destination)
        guard ids != clientBuilds.map(\.id) else { return }
        if !isDemo && !allowLiveOperation() { return }
        clientBuilds = ClientVersionLibrary.applyingOrder(ids, to: clientBuilds)
        if isDemo { return }
        pendingClientVersionOrder = ids
        clientVersionOrderRevision += 1
        let currentRevision = clientVersionOrderRevision
        let previous = clientVersionOrderTask
        let library = clientVersionLibrary
        let requested = ids
        beginUpdateWork()
        clientVersionOrderTask = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer { endUpdateWork() }
            do {
                let stored = try await Task.detached(priority: .utility) { try library.saveOrder(requested) }.value
                guard currentRevision == clientVersionOrderRevision else { return }
                pendingClientVersionOrder = nil
                clientBuilds = stored
                clientVersionOrderTask = nil
            } catch {
                guard currentRevision == clientVersionOrderRevision else { return }
                pendingClientVersionOrder = nil
                clientVersionOrderTask = nil
                await refreshClientBuilds()
                report(error)
            }
        }
    }

    func importClientBuild(_ url: URL) async throws -> ClientBuild {
        try requireLiveOperation()
        beginUpdateWork(); defer { endUpdateWork() }
        let library = clientVersionLibrary
        let record = try await Task.detached { try library.retain(url, source: "Local signed bundle") }.value
        await refreshClientBuilds()
        return record
    }

    func downloadClientBuild(version: String) async throws -> ClientBuild {
        try requireLiveOperation()
        beginUpdateWork(); defer { endUpdateWork() }
        let library = clientVersionLibrary
        let record = try await Task.detached { try await library.download(version: version) }.value
        await refreshClientBuilds()
        return record
    }

    func verifyClientBuild(id: String) async throws {
        try requireLiveOperation()
        beginUpdateWork(); defer { endUpdateWork() }
        let library = clientVersionLibrary
        _ = try await Task.detached { try library.verify(id: id) }.value
        await refreshClientBuilds()
    }

    func qualifyClientBuild(id: String, status: ClientQualification, note: String, name: String? = nil) async throws {
        try requireLiveOperation()
        beginUpdateWork(); defer { endUpdateWork() }
        let library = clientVersionLibrary
        _ = try await Task.detached { try library.qualify(id: id, status: status, note: note, name: name) }.value
        await refreshClientBuilds()
    }

    func versionLabel(for profile: Profile) -> String? {
        if runtime[profile.id]?.clientVersionMatches == false {
            return "Running version differs from pin: \(runtime[profile.id]?.appVersion ?? "Unknown")"
        }
        if profile.pendingClientVersion != nil { return "\(selectedVersionText(for: profile)) · on next open" }
        if let build = clientBuilds.first(where: { $0.bundlePath == profile.appPath }) { return build.customName.map { "\($0) · \(build.version)" } ?? build.version }
        return runtime[profile.id]?.appVersion.map { "Latest · \($0)" } ?? "Latest"
    }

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
                    portableSyncStatus[profile.id] = "Shared resources pending"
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
        revision += 1
        do { try await store.save(deck, revision: revision) }
        catch {
            canSave = false
            storageFailure = "Could not finish saving \(profile.name). Its folders are preserved at \(profile.homePath). Check available disk space and reopen Profile Deck. If it is absent from the list, use Adopt existing folders to recover it. \(error.localizedDescription)"
            throw DeckError.message(storageFailure!)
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
                if (previous.canonicalHome != profile.canonicalHome || previous.canonicalData != profile.canonicalData || previous.authMode != profile.authMode), openAIBillingProfiles.contains(profile.id) {
                    try OpenAIOrganizationBilling.removeCredential(profileID: profile.id)
                    openAIBillingProfiles.remove(profile.id)
                    billingConnectionRevisions[profile.id, default: 0] += 1
                }
                if previous.canonicalHome != profile.canonicalHome || previous.canonicalData != profile.canonicalData || previous.appPath != profile.appPath {
                    updated.observedAccount = nil; updated.verifiedAuthMode = nil; updated.identityCheckedAt = nil
                    // Organization association was reviewed for the old runtime only.
                    updated.billingSourceID = nil
                    deck.usage.removeAll { $0.profileID == profile.id }
                    usageChecks[profile.id] = nil; runtime[profile.id] = nil; sharing[profile.id] = nil
                }
                deck.profiles[i] = updated
                if previous.name.caseInsensitiveCompare(updated.name) != .orderedSame {

                }
                persist()
                if previous.automaticallySharesResources != updated.automaticallySharesResources {
                    portableSyncStatus[profile.id] = nil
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
    private func applyNativeMenuBarIconPreference(for profile: Profile) async {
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
        if openAIBillingProfiles.contains(profile.id) {
            do { try OpenAIOrganizationBilling.removeCredential(profileID: profile.id) }
            catch { report(error); return }
            openAIBillingProfiles.remove(profile.id)
            billingConnectionRevisions[profile.id, default: 0] += 1
        }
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
        guard !isDemo, registryLoaded, canSave,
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
    private func applyLocalThreadLinks(for profile: Profile) async {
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
    func saveHandoff(_ handoff: Handoff) { var h = handoff; h.updatedAt = Date(); if let i = deck.handoffs.firstIndex(where: { $0.id == h.id }) { deck.handoffs[i] = h } else { deck.handoffs.append(h) }; persist() }
    func removeHandoff(_ id: UUID) { if let handoff = deck.handoffs.first(where: { $0.id == id }) { deck.archivedHandoffs.append(handoff) }; deck.handoffs.removeAll { $0.id == id }; persist() }
    func restoreHandoff(_ id: UUID) { if let handoff = deck.archivedHandoffs.first(where: { $0.id == id }) { deck.archivedHandoffs.removeAll { $0.id == id }; saveHandoff(handoff) } }
    func copyAndOpen(_ handoff: Handoff) {
        guard handoff.ownershipReleased, !handoff.objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let profile = deck.profiles.first(where: { $0.id == handoff.destinationProfileID }),
              FileManager.default.fileExists(atPath: handoff.workspacePath) else { errorMessage = "Choose an available workspace and destination, enter the objective, and release source ownership before continuing."; return }
        guard handoff.canTransferSourceContext else {
            errorMessage = "A private or unsupported conversation link cannot transfer to another profile. Replace it with a ChatGPT shared-conversation link, or capture the context in the reviewed brief."
            return
        }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(handoff.rendered, forType: .string)
        var copied = handoff; copied.state = .ready; saveHandoff(copied)
        open(profile)
        record("Handoffs", "Copied reviewed handoff. It was not submitted to the destination.")
    }
    func acknowledgeHandoff(_ id: UUID) { if let i = deck.handoffs.firstIndex(where: { $0.id == id }) { deck.handoffs[i].state = .acknowledged; persist() } }
    func markRead(_ task: TaskObservation) { if let i = deck.tasks.firstIndex(where: { $0.id == task.id && $0.profileID == task.profileID }) { deck.tasks[i].unread = false; persist() } }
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
        guard !isDemo, canSave else { return }
        let registerDefault = LoginItemPolicy.shouldRegisterByDefault(
            isDemo: isDemo, isNewInstallation: isNewInstallation,
            initializationRecorded: deck.settings.launchAtLoginInitialized == true,
            requestedEnabled: deck.settings.launchAtLogin, status: loginItemService.status)
        if deck.settings.launchAtLoginInitialized != true {
            deck.settings.launchAtLoginInitialized = true
            // Record the one-shot decision before touching system registration.
            revision += 1
            do { try await store.save(deck, revision: revision) }
            catch { canSave = false; storageFailure = error.localizedDescription; report(error); return }
        }
        loginItemReady = true
        if registerDefault { setLaunchAtLogin(true) }
        else { refreshLoginItemStatus() }
    }
    func setLaunchAtLogin(_ enabled: Bool) {
        guard !isDemo, canSave, loginItemReady else { return }
        loginItemError = nil
        deck.settings.launchAtLoginInitialized = true
        do { loginItemStatus = try loginItemService.setEnabled(enabled) }
        catch { loginItemError = error.localizedDescription; loginItemStatus = loginItemService.status }
        deck.settings.launchAtLogin = loginItemStatus == .enabled || loginItemStatus == .requiresApproval
        persist()
    }
    func refreshLoginItemStatus() {
        guard !isDemo, canSave, loginItemReady else { return }
        loginItemStatus = loginItemService.status
        let registered = loginItemStatus == .enabled || loginItemStatus == .requiresApproval
        if deck.settings.launchAtLogin != registered {
            deck.settings.launchAtLogin = registered
            persist()
        }
    }
    func openLoginItemSettings() { guard !isDemo else { return }; loginItemService.openSystemSettings() }
    func enableNotifications() async { beginUpdateWork(); defer { endUpdateWork() }; guard allowLiveOperation() else { return }; do { deck.settings.notificationsEnabled = try await notifications.requestPermission(); persist() } catch { report(error) } }
    func loginAPI(_ profile: Profile, key: String) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { try await native.loginAPI(profile: profile, key: key); let identity = try await native.verifyAccount(profile: profile); var p=profile; p.observedAccount=identity.0; p.verifiedAuthMode=identity.1; p.identityCheckedAt=Date(); update(p) } catch { report(error) } } }
    func verifyIdentity(_ profile:Profile) { guard allowLiveOperation() else { return }; beginUpdateWork(); Task { defer { endUpdateWork() }; do { let result = try await native.verifyAccount(profile:profile); var p=profile; p.observedAccount=result.0; p.verifiedAuthMode=result.1; p.identityCheckedAt=Date(); update(p) } catch { report(error) } } }
    func report(_ error: Error) { errorMessage = error.localizedDescription; record("Error", "An operation failed. Review the current error message.") }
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
        let text = "Profile Deck 0.1.0\nProfiles: \(deck.profiles.count)\nShared sources: \(deck.world.workspacePaths.count) workspace(s)\nTask observation: unavailable unless verified per native instance\n\n" + runtime.values.map { "Client \($0.appVersion ?? "unknown"): \($0.state.rawValue)" }.sorted().joined(separator:"\n") + "\n\n" + deck.diagnostics.map { "\($0.date.ISO8601Format()) [\($0.category)] \($0.message)" }.joined(separator:"\n")
        try await Task.detached { try text.write(to:url,atomically:true,encoding:.utf8) }.value
    }
    private func acquireManagerStorage() throws {
        guard !isDemo, managerLock == nil else { return }
        do { managerLock = try ManagerInstanceLock(directory: storageDirectory) }
        catch { canSave = false; storageFailure = error.localizedDescription; throw error }
    }
    private func requireLiveOperation() throws {
        try acquireManagerStorage()
        if !canSave { throw DeckError.message("Restore the manager database before making changes. Existing native profile data is intact.") }
        if isDemo { throw DeckError.message("Demo mode cannot modify native profiles or authenticate accounts. Open the regular app to configure your profiles.") }
    }
    private func allowLiveOperation() -> Bool { do { try requireLiveOperation(); return true } catch { report(error); return false } }
    private nonisolated static func prepareOwnedDirectories(_ profile:Profile) async throws {
        try await Task.detached {
            let manager = FileManager.default
            for path in [profile.homePath, profile.dataPath] {
                let directory = URL(fileURLWithPath:path)
                let marker = directory.appendingPathComponent(".profile-deck-owner")
                if manager.fileExists(atPath:path) {
                    guard (try? String(contentsOf:marker,encoding:.utf8)) == profile.id.uuidString else { throw DeckError.message("The selected folder already contains unmanaged data. Adopt it explicitly instead of preparing it as a new profile.") }
                } else {
                    try manager.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                    try profile.id.uuidString.write(to:marker,atomically:true,encoding:.utf8)
                }
            }
        }.value
    }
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
    private func record(_ category:String,_ message:String) {
        deck.diagnostics.append(DiagnosticEvent(category:category,message:message))
        let limit=Date().addingTimeInterval(-7*86400); deck.diagnostics=Array(deck.diagnostics.filter{$0.date>limit}.suffix(2000)); persist()
    }
    private func persist(allowedRemovedProfileIDs: Set<UUID> = []) {
        guard registryLoaded, canSave, !isDemo else { return }
        beginUpdateWork()
        // Queue every save attempt before resolving its storage dependency. This
        // keeps quit/update coordination truthful even when storage is already
        // unavailable, and preserves the in-memory change with an actionable
        // error instead of silently dropping the attempted save.
        Task {
            defer { endUpdateWork() }
            do {
                try acquireManagerStorage()
                revision += 1
                try await store.save(deck, revision: revision, allowedRemovedProfileIDs: allowedRemovedProfileIDs)
            } catch {
                errorMessage = error.localizedDescription
                canSave = false
                storageFailure = error.localizedDescription
            }
        }
    }
}
