import Foundation

extension AppModel {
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
        do { try await saveRegistry() }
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
        do { try await saveRegistry() }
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
}
