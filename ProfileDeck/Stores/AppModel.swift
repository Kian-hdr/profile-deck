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
    @ObservationIgnored var billingConnectionOperations: Set<UUID> = []
    @ObservationIgnored var billingConnectionRevisions: [UUID: UInt64] = [:]
    @ObservationIgnored var clientVersionOrderTask: Task<Void, Never>?
    @ObservationIgnored var pendingClientVersionOrder: [String]?
    @ObservationIgnored var clientVersionOrderRevision = 0
    var recentClientVersions: [String] = []
    var versionProbeResults: [UUID: String] = [:]
    @ObservationIgnored var drainingVersionRequests = false
    var clientVersionLibrary: ClientVersionLibrary { ClientVersionLibrary(managerDirectory: storageDirectory) }
    var shortcutError: String?
    var loginItemStatus: LoginItemStatus = .notRegistered
    var loginItemError: String?
    let isDemo: Bool
    @ObservationIgnored private var managerLock: ManagerInstanceLock?
    @ObservationIgnored let storageDirectory: URL
    private(set) var storageFailure: String?
    @ObservationIgnored private let store: DeckStore
    @ObservationIgnored let loginItemService: any LoginItemServicing
    @ObservationIgnored var loginItemReady = false
    @ObservationIgnored let native = NativeAdapter()
    @ObservationIgnored let nativeMenuBarIcons = NativeMenuBarIconPreference()
    @ObservationIgnored let shared = SharingService()
    @ObservationIgnored let portableProjects = PortableProjectSync()
    @ObservationIgnored var portableSyncingProfiles: Set<UUID> = []
    private(set) var portableSyncStatus: [UUID: String] = [:]
    @ObservationIgnored let integrations = IntegrationService()
    @ObservationIgnored let provisioning: CapabilityProvisioning
    @ObservationIgnored var capabilityTask: Task<Void, Never>?
    @ObservationIgnored var capabilityTimer: Task<Void, Never>?
    @ObservationIgnored var capabilityProfileID: UUID?
    @ObservationIgnored var capabilityChecks: [UUID: (next: Date, failures: Int)] = [:]
    @ObservationIgnored var capabilitySourceVersion: String?
    @ObservationIgnored var refreshingRuntime = false
    @ObservationIgnored private var completedStartupDiscovery = false
    @ObservationIgnored var monitor: Task<Void,Never>?
    @ObservationIgnored private var runtimeMonitor: Task<Void,Never>?
    @ObservationIgnored private var runtimeRecheck: Task<Void,Never>?
    @ObservationIgnored private var runtimeMaintenance: Task<Void,Never>?
    @ObservationIgnored private var nativeLifecycleObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var startup: Task<Void,Never>?
    @ObservationIgnored private var bootstrapTask: Task<Void,Never>?
    @ObservationIgnored var monitoringEnabled = true
    private(set) var registryLoaded = false
    private(set) var isPreparingToQuit = false
    @ObservationIgnored private var canSave = true
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored var refreshing = false
    @ObservationIgnored var usageReadingProfileID: UUID?
    @ObservationIgnored var usageChecks: [UUID: (next: Date, failures: Int)] = [:]
    @ObservationIgnored var configuringLocalThreadLinks: Set<UUID> = []
    @ObservationIgnored var attemptedLocalThreadLinks: Set<UUID> = []
    private(set) var opening: Set<UUID> = []
    private(set) var closing: Set<UUID> = []
    private(set) var forceQuitOffer: (profile: Profile, identity: NativeProcessIdentity)?
    private var activeUpdateOperations = 0
    @ObservationIgnored var deliveringNotifications: Set<String> = []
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
        catch { markStorageFailure(error.localizedDescription); report(error); return }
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

    private func restorePendingNativeSettings() {
        for profile in deck.profiles {
            if let desired = profile.nativeMenuBarIconVisible,
               (try? NativeMenuBarIconPreference.storedVisibility(for: profile)) != desired {
                pendingNativeMenuBarIconIDs.insert(profile.id)
            }
        }
    }
    func publishRuntime(_ incoming: RuntimeSnapshot) {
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
        try await saveRegistry()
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
    func report(_ error: Error) { errorMessage = error.localizedDescription; record("Error", "An operation failed. Review the current error message.") }
    func setPortableSyncStatus(_ status: String?, for profileID: UUID) {
        portableSyncStatus[profileID] = status
    }

    func setBillingConnected(_ connected: Bool, for profileID: UUID) {
        if connected { openAIBillingProfiles.insert(profileID) }
        else { openAIBillingProfiles.remove(profileID) }
    }

    func markStorageFailure(_ message: String) {
        canSave = false
        storageFailure = message
    }

    func readSavedRegistry() async throws -> PersistedDeck? {
        try await store.load()
    }

    func saveRegistry(allowedRemovedProfileIDs: Set<UUID> = []) async throws {
        revision += 1
        try await store.save(deck, revision: revision, allowedRemovedProfileIDs: allowedRemovedProfileIDs)
    }

    private func acquireManagerStorage() throws {
        guard !isDemo, managerLock == nil else { return }
        do { managerLock = try ManagerInstanceLock(directory: storageDirectory) }
        catch { markStorageFailure(error.localizedDescription); throw error }
    }
    func requireLiveOperation() throws {
        try acquireManagerStorage()
        if !canSave { throw DeckError.message("Restore the manager database before making changes. Existing native profile data is intact.") }
        if isDemo { throw DeckError.message("Demo mode cannot modify native profiles or authenticate accounts. Open the regular app to configure your profiles.") }
    }
    func allowLiveOperation() -> Bool { do { try requireLiveOperation(); return true } catch { report(error); return false } }
    nonisolated static func prepareOwnedDirectories(_ profile:Profile) async throws {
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
    func record(_ category:String,_ message:String) {
        deck.diagnostics.append(DiagnosticEvent(category:category,message:message))
        let limit=Date().addingTimeInterval(-7*86400); deck.diagnostics=Array(deck.diagnostics.filter{$0.date>limit}.suffix(2000)); persist()
    }
    func persist(allowedRemovedProfileIDs: Set<UUID> = []) {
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
                try await saveRegistry(allowedRemovedProfileIDs: allowedRemovedProfileIDs)
            } catch {
                errorMessage = error.localizedDescription
                markStorageFailure(error.localizedDescription)
            }
        }
    }
}
