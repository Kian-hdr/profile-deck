import XCTest
@testable import ProfileDeck

final class SharingServiceTests: XCTestCase {
    private func fixture() throws -> (URL, Profile, Profile, SharedWorld) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckSharingTests-" + UUID().uuidString)
        let source = root.appendingPathComponent("source"), target = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for name in ["skills", "rules", "pets", "memories", "plugins/cache"] {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("# Shared instructions\nKeep account data separate.\n".utf8).write(to: source.appendingPathComponent("AGENTS.md"))
        try Data("{}".utf8).write(to: source.appendingPathComponent("keybindings.json"))
        let first = Profile(name: "Source", homePath: source.path, dataPath: root.appendingPathComponent("source-data").path)
        let second = Profile(name: "Target", homePath: target.path, dataPath: root.appendingPathComponent("target-data").path)
        let world = SharedWorld(sourceHome: source.path, memoryOwnerID: first.id)
        return (root, first, second, world)
    }

    func testPortablePreferencesCopyOnlyValidatedSourceLeavesAndPreserveTargetFields() async throws {
        let (root, source, target, originalWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = originalWorld
        world.managedPreferenceKeys = ["model", "model_reasoning_effort", "service_tier", "instructions", "developer_instructions", "account"]
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "model", value: .string("fixture-model"))
        await provider.set(profile: source, key: "model_reasoning_effort", value: .string("high"))
        await provider.set(profile: source, key: "service_tier", value: .string("priority"))
        await provider.set(profile: source, key: "instructions", value: .string("fixture-private-content"))
        await provider.set(profile: source, key: "desktop", value: .object([
            "appearanceTheme": .string("dark"),
            "appearanceDarkCodeThemeId": .string("vercel"),
            "appearanceDarkChromeTheme": .object([
                "accent": .string("#3a83f7"), "contrast": .number(50),
                "fonts": .object(["code": .string("Geist Mono"), "privateLeaf": .string("fixture-private-font")]),
                "semanticColors": .object(["diffAdded": .string("#00ad3a")]),
                "unrelated": .string("fixture-source-only"),
            ]),
            "accountSetting": .string("fixture-account-setting"),
        ]))
        await provider.set(profile: target, key: "service_tier", value: .string("default"))
        await provider.set(profile: target, key: "instructions", value: .string("target instructions"))
        await provider.set(profile: target, key: "model_verbosity", value: .string("low"))
        await provider.set(profile: target, key: "desktop", value: .object([
            "appearanceDarkChromeTheme": .object([
                "accent": .string("#006efe"), "opaqueWindows": .bool(true),
                "fonts": .object(["ui": .string("System UI")]),
                "semanticColors": .object(["skill": .string("#9540d5")]),
                "unrelated": .string("target-only"),
            ]),
            "accountSetting": .string("target-account-setting"),
        ]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let result = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        let transaction = try XCTUnwrap(result)
        XCTAssertEqual(transaction.state, .applied)
        let sourceModel = await provider.value(profile: source, key: "model")
        XCTAssertEqual(sourceModel, .string("fixture-model"))
        let checks: [String: JSONValue] = [
            "model": .string("fixture-model"), "model_reasoning_effort": .string("high"),
            "service_tier": .string("default"), "instructions": .string("target instructions"),
            "model_verbosity": .string("low"),
            "desktop.appearanceTheme": .string("dark"), "desktop.appearanceDarkCodeThemeId": .string("vercel"),
            "desktop.appearanceDarkChromeTheme.accent": .string("#3a83f7"),
            "desktop.appearanceDarkChromeTheme.contrast": .number(50),
            "desktop.appearanceDarkChromeTheme.opaqueWindows": .bool(true),
            "desktop.appearanceDarkChromeTheme.fonts.code": .string("Geist Mono"),
            "desktop.appearanceDarkChromeTheme.fonts.ui": .string("System UI"),
            "desktop.appearanceDarkChromeTheme.fonts.privateLeaf": .null,
            "desktop.appearanceDarkChromeTheme.semanticColors.diffAdded": .string("#00ad3a"),
            "desktop.appearanceDarkChromeTheme.semanticColors.skill": .string("#9540d5"),
            "desktop.appearanceDarkChromeTheme.unrelated": .string("target-only"),
            "desktop.accountSetting": .string("target-account-setting"),
        ]
        for (key, value) in checks {
            let actual = await provider.value(profile: target, key: key)
            XCTAssertEqual(actual, value, key)
        }
        let recovery = try String(contentsOfFile: XCTUnwrap(transaction.recoveryPath), encoding: .utf8)
        for forbidden in ["fixture-private-content", "fixture-account-setting", "target-account-setting", "fixture-private-font", "fixture-source-only", "target-only", "service_tier"] {
            XCTAssertFalse(recovery.contains(forbidden))
        }
        let repeated = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertNil(repeated)
        try await service.restore(transaction: transaction)
        let restored = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.accent")
        XCTAssertEqual(restored, .string("#006efe"))
        let preserved = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.fonts.ui")
        XCTAssertEqual(preserved, .string("System UI"))
    }

    func testPortablePreferencesUseOpenSourceAndDeferUnknownRetainedLeaves() async throws {
        let (root, source, originalTarget, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var target = originalTarget
        target.clientVersionID = "retained-fixture"
        let provider = FixtureConfiguration()
        await provider.set(profile: target, key: "desktop", value: .object([
            "appearanceDarkChromeTheme": .object([
                "accent": .string("#006efe"), "fonts": .object(["ui": .string("System UI")]),
            ]),
        ]))
        let sourceValues: [String: JSONValue] = [
            "model": .string("fixture-model"),
            "desktop": .object([
                "appearanceTheme": .string("dark"),
                "appearanceDarkChromeTheme": .object([
                    "accent": .string("#3a83f7"), "contrast": .number(50),
                    "fonts": .object(["code": .string("Geist Mono")]),
                ]),
            ]),
        ]
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: $0.id == source.id ? .open : .closed) },
            readOpenSource: { profile in
                guard profile.id == source.id else { throw DeckError.message("Wrong profile") }
                return sourceValues
            },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let result = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(result?.state, .applied)
        XCTAssertTrue(result?.detail.contains("Deferred settings") == true)
        let accent = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.accent")
        XCTAssertEqual(accent, .string("#3a83f7"))
        let absent = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.contrast")
        XCTAssertEqual(absent, .null)
        let sourceRead = await provider.readProfiles.contains(source.id)
        XCTAssertFalse(sourceRead)
        let work = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(work?.state, .pending)
        XCTAssertNil(work?.recoveryPath)
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 1)
    }

    func testPortablePreferencesCreateAppearanceForQualifiedRetainedBuild() async throws {
        let (root, source, originalTarget, originalWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = originalWorld
        world.managedPreferenceKeys = ["model", "model_reasoning_effort", "model_verbosity", "model_reasoning_summary", "personality"]
        var target = originalTarget
        target.clientVersionID = "7d1b2a23126e08e0f0519839aa061f8010164c5cc761da4cf28eb258e0853ac1"
        let provider = FixtureConfiguration(wrapContrastReadback: true)
        await provider.set(profile: source, key: "model", value: .string("gpt-5.2"))
        await provider.set(profile: source, key: "model_reasoning_effort", value: .string("high"))
        await provider.set(profile: source, key: "model_reasoning_summary", value: .string("concise"))
        let fontStack = #""Geist Mono", ui-monospace, "SFMono-Regular""#
        let theme: JSONValue = .object([
            "accent": .string("#123456"), "contrast": .number(40),
            "fonts": .object(["code": .string(fontStack), "ui": .string("-apple-system, system-ui")]),
            "semanticColors": .object(["skill": .string("#a123bc")]),
        ])
        let desktopPreferences: [String: JSONValue] = [
            "appshotSoundEnabled": .bool(true), "composerPlainTextMode": .bool(false),
            "default-workspace-full-view": .bool(true), "dictationPlaybackDuckingEnabled": .bool(false),
            "show-context-window-usage": .bool(true), "toys-audio-visualizer-enabled": .bool(false),
            "toys-confetti-enabled": .bool(true), "usePointerCursors": .bool(false),
            "conversationDetailMode": .string("STEPS_COMMANDS"), "followUpQueueMode": .string("queue"),
            "notifications-turn-mode": .string("unfocused"), "open-link-in-target-preference": .string("in-app-browser"),
        ]
        let desktopAppearance: [String: JSONValue] = [
            "appearanceTheme": .string("dark"), "appearanceDiffMarkerStyle": .string("gutter"),
            "appearanceLightCodeThemeId": .string("github-light"), "appearanceDarkCodeThemeId": .string("vercel"),
            "appearanceLightChromeTheme": theme, "appearanceDarkChromeTheme": theme,
            "approvalMode": .string("unrestricted"), "accountSetting": .string("example-account"),
        ]
        await provider.set(profile: source, key: "desktop", value: .object(desktopPreferences.merging(desktopAppearance) { first, _ in first }))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let result = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        let transaction = try XCTUnwrap(result)
        XCTAssertEqual(transaction.state, .applied)
        XCTAssertFalse(transaction.detail.contains("Deferred"))
        let checks: [String: JSONValue] = [
            "model": .string("gpt-5.2"), "model_reasoning_effort": .string("high"),
            "model_reasoning_summary": .string("concise"), "desktop.appearanceTheme": .string("dark"),
            "desktop.appearanceLightCodeThemeId": .string("github-light"), "desktop.appearanceDarkCodeThemeId": .string("vercel"),
            "desktop.appearanceDiffMarkerStyle": .string("gutter"),
            "desktop.appearanceLightChromeTheme.accent": .string("#123456"),
            "desktop.appearanceDarkChromeTheme.contrast": .number(40),
            "desktop.appearanceDarkChromeTheme.fonts.code": .string(fontStack),
            "desktop.appearanceDarkChromeTheme.fonts.ui": .string("-apple-system, system-ui"),
            "desktop.approvalMode": .null, "desktop.accountSetting": .null,
        ].merging(Dictionary(uniqueKeysWithValues: desktopPreferences.map { ("desktop.\($0.key)", $0.value) })) { first, _ in first }
        for (key, value) in checks {
            let actual = await provider.value(profile: target, key: key)
            XCTAssertEqual(actual, value, key)
        }
        let repeated = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertNil(repeated)
        try await service.restore(transaction: transaction)
        let removed = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.contrast")
        XCTAssertEqual(removed, .null)
    }

    func testPortablePreferencesRejectUnsafeFontStacksWithoutReplacingTarget() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        await provider.set(profile: target, key: "desktop", value: .object([
            "appearanceDarkChromeTheme": .object(["fonts": .object(["code": .string("SF Mono")])]),
        ]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let unsafe = [#""Geist Mono", "sk-fixture-secret""#, "monospace, bearer fixture", "Geist Mono sk-fixture-secret", "Geist Mono, url(https://example.com)",
                      #""Geist Mono, monospace"#, "Geist Mono; color: red", "Geist Mono\n, monospace", "Geist Mono,,monospace"]
        for value in unsafe {
            await provider.set(profile: source, key: "desktop", value: .object([
                "appearanceDarkChromeTheme": .object(["fonts": .object(["code": .string(value)])]),
            ]))
            let result = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
            XCTAssertEqual(result?.state, .pending)
            XCTAssertNil(result?.recoveryPath)
            let actual = await provider.value(profile: target, key: "desktop.appearanceDarkChromeTheme.fonts.code")
            XCTAssertEqual(actual, .string("SF Mono"))
        }
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 0)
    }

    func testPortablePreferencesOptOutAndOpenTargetNeverReadOrWriteConfiguration() async throws {
        let (root, source, originalTarget, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var target = originalTarget
        target.automaticSharing = false
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .open) },
            readOpenSource: { _ in throw DeckError.message("No read permitted") },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let optOut = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertNil(optOut)
        target.automaticSharing = true
        let openTarget = try await service.synchronizePortablePreferences(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(openTarget?.state, .pending)
        let reads = await provider.readProfiles
        let writes = await provider.writeCount
        XCTAssertTrue(reads.isEmpty)
        XCTAssertEqual(writes, 0)
    }

    func testVersionedUserConfigurationAcceptsAnAliasForTheSameProfileHome() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("profile-config-alias-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home")
        let alias = root.appendingPathComponent("alias")
        try files.createDirectory(at: home, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: home)
        let providerPath = alias.appendingPathComponent("config.toml").path
        let profile = Profile(name: "Fixture", homePath: home.path, dataPath: root.appendingPathComponent("data").path)
        let service = SharingService(rpc: { _, _, _ in
            .object([
                "config": .object([:]),
                "layers": .array([.object([
                    "name": .object(["type": .string("user"), "file": .string(providerPath)]),
                    "version": .string("fixture-version"),
                    "config": .object([:])
                ])])
            ])
        })
        let configuration = try await service.readConfiguration(profile)
        XCTAssertEqual(configuration.userFile, providerPath)
        XCTAssertEqual(configuration.version, "fixture-version")
    }

    func testNewProfileBootstrapPrecedesProviderDefaultsAndIsIdempotent() async throws {
        let (root, source, originalTarget, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var target = originalTarget; target.createdByDeck = true
        let home = URL(fileURLWithPath: target.homePath)
        try target.id.uuidString.write(to: home.appendingPathComponent(".profile-deck-owner"), atomically: true, encoding: .utf8)
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { profile in
            RuntimeSnapshot(profileID: profile.id, state: profile.id == source.id ? .open : .closed)
        }, rpc: { profile, method, params in
            // The real provider installs system skills during its first read.
            let skills = URL(fileURLWithPath: profile.homePath).appendingPathComponent("skills")
            guard skills.resolvingSymlinksInPath().path == URL(fileURLWithPath: world.sourceHome).appendingPathComponent("skills").path else {
                throw DeckError.message("Provider initialized before shared skills were prepared")
            }
            return try await provider.call(profile, method, params)
        })
        let bootstrap = try await service.prepareNewProfileSources(profile: target, world: world)
        XCTAssertEqual(bootstrap?.state, .applied)
        XCTAssertEqual(bootstrap?.safeToLaunch, false)
        XCTAssertNotNil(bootstrap?.recoveryPath)
        let repeated = try await service.prepareNewProfileSources(profile: target, world: world)
        XCTAssertNil(repeated)
        let applied = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(applied.safeToLaunch, true)
    }

    func testPluginExecutableCacheRemainsProviderLocalThroughBootstrapAndApply() async throws {
        let (root, source, originalTarget, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var target = originalTarget; target.createdByDeck = true
        let home = URL(fileURLWithPath: target.homePath)
        try target.id.uuidString.write(to: home.appendingPathComponent(".profile-deck-owner"), atomically: true, encoding: .utf8)
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { profile, method, params in try await provider.call(profile, method, params) })
        _ = try await service.prepareNewProfileSources(profile: target, world: world)
        let cache = home.appendingPathComponent("plugins/cache")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path), "Bootstrap must leave runtime installation to the provider")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let runtime = cache.appendingPathComponent("provider-runtime.mjs")
        try Data("profile-local executable fixture".utf8).write(to: runtime)
        let transaction = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(transaction.state, .applied)
        XCTAssertEqual(cache.resolvingSymlinksInPath().path, cache.path)
        XCTAssertEqual(try String(contentsOf: runtime, encoding: .utf8), "profile-local executable fixture")
        let inspection = await service.inspect(profile: target, world: world)
        XCTAssertFalse(inspection.resources.contains { $0.id == "plugins/cache" })
    }

    func testBootstrapPreservesIndependentSkillsAndRequiresOwnership() async throws {
        let (root, _, originalTarget, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var target = originalTarget; target.createdByDeck = true
        let home = URL(fileURLWithPath: target.homePath)
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) })
        do { _ = try await service.prepareNewProfileSources(profile: target, world: world); XCTFail("Owner marker required") }
        catch { XCTAssertTrue(error.localizedDescription.contains("not owned")) }
        try target.id.uuidString.write(to: home.appendingPathComponent(".profile-deck-owner"), atomically: true, encoding: .utf8)
        let skills = home.appendingPathComponent("skills")
        try FileManager.default.createDirectory(at: skills, withIntermediateDirectories: true)
        try Data("private skill".utf8).write(to: skills.appendingPathComponent("user.txt"))
        do { _ = try await service.prepareNewProfileSources(profile: target, world: world); XCTFail("Independent paths must conflict") }
        catch { XCTAssertTrue(error.localizedDescription.contains("skills")) }
        XCTAssertEqual(try String(contentsOf: skills.appendingPathComponent("user.txt"), encoding: .utf8), "private skill")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("recovery").path))
    }

    func testInstructionCompareAndSwapAndRecovery() async throws {
        let (root, _, _, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"))
        let original = try await service.readInstructions(world: world)
        let transaction = try await service.saveInstructions(world: world, text: "# Revised\n", expectedHash: original.1)
        XCTAssertEqual(transaction.state, .applied)
        do {
            _ = try await service.saveInstructions(world: world, text: "stale", expectedHash: original.1)
            XCTFail("Stale writes must fail")
        } catch { XCTAssertTrue(error.localizedDescription.contains("changed")) }
        try await service.restore(transaction: transaction)
        let restored = try await service.readInstructions(world: world)
        XCTAssertEqual(restored.0, original.0)
        XCTAssertEqual(restored.1, original.1)
    }

    func testRecoveryDoesNotOverwriteLaterInstructionEdit() async throws {
        let (root, _, _, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"))
        let original = try await service.readInstructions(world: world)
        let transaction = try await service.saveInstructions(world: world, text: "first change", expectedHash: original.1)
        try Data("external newer change".utf8).write(to: URL(fileURLWithPath: world.sourceHome).appendingPathComponent("AGENTS.md"))
        do { try await service.restore(transaction: transaction); XCTFail("Recovery must preserve intervening edits") }
        catch { XCTAssertTrue(error.localizedDescription.contains("newer work")) }
    }

    func testNewProfileGetsLinksAndMemoryGuardWhileSourceOpen() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { profile in RuntimeSnapshot(profileID: profile.id, state: profile.id == source.id ? .open : .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let transaction = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(transaction.state, .pending)
        XCTAssertEqual(transaction.safeToLaunch, true)
        let memory = await provider.value(profile: target, key: "memories.generate_memories")
        XCTAssertEqual(memory, .bool(false))
        let inspection = await service.inspect(profile: target, world: world)
        XCTAssertTrue(inspection.resources.filter { ["skills", "AGENTS.md", "memories"].contains($0.id) }.allSatisfy { $0.state == .shared })
        let sourceWasRead = await provider.readProfiles.contains(source.id)
        XCTAssertFalse(sourceWasRead)
    }

    func testIndependentFilesAreNotOverwritten() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = URL(fileURLWithPath: target.homePath).appendingPathComponent("AGENTS.md")
        try Data("Private instructions".utf8).write(to: path)
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        do { _ = try await service.apply(profile: target, world: world, allProfiles: [source, target]); XCTFail("Independent instruction file must conflict") }
        catch { XCTAssertTrue(error.localizedDescription.contains("independent")) }
        XCTAssertEqual(try String(contentsOf: path, encoding: .utf8), "Private instructions")
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 0)
    }

    func testAutomaticSharingUsesOpenSourceAndPreservesTargetOverrides() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        let shared: JSONValue = .object(["url": .string("https://fixture.example/mcp")])
        let independent: JSONValue = .object(["url": .string("https://override.example/mcp")])
        let disabled: JSONValue = .object(["url": .string("https://fixture.example/mcp"), "enabled": .bool(false)])
        await provider.set(profile: target, key: "mcp_servers", value: .object(["independent": independent, "disabled": disabled]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: {
            RuntimeSnapshot(profileID: $0.id, state: $0.id == source.id ? .open : .closed)
        }, readOpenSource: { profile in
            XCTAssertEqual(profile.id, source.id)
            return ["mcp_servers": .object([
                "portable": shared, "independent": shared, "disabled": shared,
                "credential": .object(["url": .string("https://fixture.example/mcp?token=fixture")]),
                "localScript": .object(["command": .string("/bin/sh")])
            ])]
        }, rpc: { profile, method, params in
            XCTAssertEqual(profile.id, target.id)
            return try await provider.call(profile, method, params)
        })
        let applied = try await service.apply(profile: target, world: world, allProfiles: [source, target], capabilitiesOnly: true)
        XCTAssertEqual(applied.state, .applied)
        let mcp = await provider.value(profile: target, key: "mcp_servers")
        XCTAssertEqual(mcp.object, ["portable": shared, "independent": independent, "disabled": disabled])
        let memory = await provider.value(profile: target, key: "memories.generate_memories")
        XCTAssertEqual(memory, .bool(false))
        let memoryPath = URL(fileURLWithPath: target.homePath).appendingPathComponent("memories")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: memoryPath.path), source.homePath + "/memories")
        let repeated = try await service.apply(profile: target, world: world, allProfiles: [source, target], capabilitiesOnly: true)
        XCTAssertNil(repeated.recoveryPath)
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 1)
    }

    func testManagedMCPRemovalPreservesUnrelatedDefinition() async throws {
        let (root, source, target, initialWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = initialWorld; world.managedMCPNames = ["retired"]
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "mcp_servers", value: .object(["retired": .object(["command": .string("fixture")])]))
        await provider.set(profile: target, key: "mcp_servers", value: .object(["private": .object(["command": .string("private-fixture")])]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let first = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(first.state, .applied)
        world.managedMCPNames = []; world.revision = UUID().uuidString
        let removal = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(removal.state, .applied)
        let retired = await provider.value(profile: target, key: "mcp_servers.retired")
        let untouched = await provider.value(profile: target, key: "mcp_servers.private.command")
        let originalSource = await provider.value(profile: source, key: "mcp_servers.retired.command")
        XCTAssertEqual(retired, .null)
        XCTAssertEqual(untouched, .string("private-fixture"))
        XCTAssertEqual(originalSource, .string("fixture"))
        try await service.restore(transaction: removal)
        let recovered = await provider.value(profile: target, key: "mcp_servers.retired.command")
        XCTAssertEqual(recovered, .string("fixture"))
    }

    func testUnsharingRestoresReviewedOriginalProfileDefinition() async throws {
        let (root, source, target, initialWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = initialWorld; world.managedMCPNames = ["shared"]
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "mcp_servers", value: .object(["shared": .object(["command": .string("shared-fixture")])]))
        await provider.set(profile: target, key: "mcp_servers", value: .object(["shared": .object(["command": .string("user-fixture")])]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let preview = try await service.preview(profile: target, world: world, allProfiles: [source, target])
        XCTAssertNotNil(preview.token)
        XCTAssertTrue(preview.resources.contains { $0.detail.contains("user-fixture") && $0.detail.contains("shared-fixture") })
        let applied = try await service.apply(profile: target, world: world, allProfiles: [source, target], expectedPreviewToken: preview.token)
        XCTAssertEqual(applied.state, .applied)
        world.managedMCPNames = []; world.revision = UUID().uuidString
        let removal = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(removal.state, .applied)
        let restored = await provider.value(profile: target, key: "mcp_servers.shared.command")
        XCTAssertEqual(restored, .string("user-fixture"))
    }

    func testUnsharingPreservesExternallyChangedManagedDefinition() async throws {
        let (root, source, target, initialWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = initialWorld; world.managedMCPNames = ["shared"]
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "mcp_servers", value: .object(["shared": .object(["command": .string("shared-fixture")])]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        _ = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        await provider.set(profile: target, key: "mcp_servers", value: .object(["shared": .object(["command": .string("external-fixture")])]))
        world.managedMCPNames = []; world.revision = UUID().uuidString
        let removal = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(removal.state, .conflict)
        let preserved = await provider.value(profile: target, key: "mcp_servers.shared.command")
        XCTAssertEqual(preserved, .string("external-fixture"))
    }

    func testPreviewBindsSourceTargetAndWorldBeforeWrites() async throws {
        let (root, source, target, initialWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = initialWorld
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "model", value: .string("source-model"))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        for changed in ["target", "source", "world"] {
            let preview = try await service.preview(profile: target, world: world, allProfiles: [source, target])
            XCTAssertNotNil(preview.token)
            if changed == "target" { await provider.set(profile: target, key: "unrelated", value: .bool(true)) }
            if changed == "source" { await provider.set(profile: source, key: "model", value: .string("new-source-model")) }
            if changed == "world" { world.revision = UUID().uuidString }
            do { _ = try await service.apply(profile: target, world: world, allProfiles: [source, target], expectedPreviewToken: preview.token); XCTFail("Stale review must fail before writes") }
            catch { XCTAssertTrue(error.localizedDescription.contains("changed after review")) }
        }
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 0)
    }

    func testNilPreviewPreservesExistingPreferencesWhilePreparingSafeSources() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "model", value: .string("shared-model"))
        await provider.set(profile: target, key: "model", value: .string("existing-model"))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let transaction = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(transaction.state, .pending)
        XCTAssertEqual(transaction.safeToLaunch, true)
        let preserved = await provider.value(profile: target, key: "model")
        XCTAssertEqual(preserved, .string("existing-model"))
    }

    func testRecoveryDirectoryURLHintDoesNotBreakConfinement() async throws {
        let (root, _, _, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = SharingService(recoveryRoot: URL(fileURLWithPath: root.path + "/recovery", isDirectory: false))
        let original = try await service.readInstructions(world: world)
        let transaction = try await service.saveInstructions(world: world, text: "reviewed edit", expectedHash: original.1)
        try await service.restore(transaction: transaction)
        let restored = try await service.readInstructions(world: world)
        XCTAssertEqual(restored.0, original.0)
    }

    func testSourcePluginEnablementReachesNewProfile() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        await provider.set(profile: source, key: "plugins", value: .object(["fixture@market.example": .object(["enabled": .bool(true)])]))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let transaction = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        XCTAssertEqual(transaction.state, .applied)
        let enabled = await provider.value(profile: target, key: "plugins.\"fixture@market.example\".enabled")
        XCTAssertEqual(enabled, .bool(true))
    }

    func testEscapedPluginParentRejectedBeforeConfigurationWrite() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let external = root.appendingPathComponent("unrelated")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: URL(fileURLWithPath: target.homePath).appendingPathComponent("plugins"), withDestinationURL: external)
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        do { _ = try await service.apply(profile: target, world: world, allProfiles: [source, target]); XCTFail("An escaped parent must be refused") }
        catch { XCTAssertTrue(error.localizedDescription.contains("outside")) }
        let count = await provider.writeCount
        XCTAssertEqual(count, 0)
        XCTAssertFalse(SharingService.pathExists(external.appendingPathComponent("cache")))
    }

    func testRecoveryConflictsBeforeTouchingConfigurationWhenLinkRetargeted() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let provider = FixtureConfiguration()
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"), runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        let transaction = try await service.apply(profile: target, world: world, allProfiles: [source, target])
        let link = URL(fileURLWithPath: target.homePath).appendingPathComponent("skills")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("different-skills"))
        let before = await provider.writeCount
        do { try await service.restore(transaction: transaction); XCTFail("Retargeted links must conflict") }
        catch { XCTAssertTrue(error.localizedDescription.contains("retargeted")) }
        let after = await provider.writeCount
        XCTAssertEqual(before, after)
    }

    func testPackageMutationHoldsEveryReferenceLockThroughReadback() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let probe = FixtureLockProbe()
        let service = IntegrationService(runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, cli: { _, _ in
            var blocked = 0
            for profile in [source, target] {
                do { let lock = try ProfileOperationLock(home: profile.canonicalHome); withExtendedLifetime(lock) {} }
                catch { blocked += 1 }
            }
            await probe.record(blocked)
            return Data("{\"plugins\":[{\"id\":\"fixture@market\",\"name\":\"Fixture\",\"installed\":true}]}".utf8)
        })
        let transaction = try await service.perform(action: "install", integration: IntegrationStatus(id: "fixture", name: "Fixture", kind: .plugin, source: "fixture@market"), profiles: [source, target], world: world)
        XCTAssertEqual(transaction.first?.state, .applied)
        let observed = await probe.observed
        XCTAssertEqual(observed, [2, 2])
    }

    func testMCPSecretsAndUnsafeFieldsRejected() throws {
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["http_headers": .object(["Authorization": .string("fixture")])])))
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["url": .string("https://example.test/mcp?token=fixture")])))
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["url": .string("https://example.test/access/opaque-access-value/mcp")])))
        XCTAssertNoThrow(try SharingService.validateMCP(.object(["url": .string("https://example.test/v1/mcp")])))
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["command": .string("fixture"), "args": .array([.string("--api-key=fixture")]) ])))
        XCTAssertNoThrow(try SharingService.validateMCP(.object(["command": .string("fixture"), "args": .array([.string("serve")]) ])))
    }

    func testSkillDiscoveryIncludesSystemGroupAndReportsMalformedOrLargeFiles() async throws {
        let (root, _, _, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let skills = URL(fileURLWithPath: world.sourceHome).appendingPathComponent("skills")
        for name in ["direct", ".system/nested", "broken", "large"] {
            try FileManager.default.createDirectory(at: skills.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        try Data("---\nname: direct-name\ndescription: Fixture\n---\n# Skill".utf8).write(to: skills.appendingPathComponent("direct/SKILL.md"))
        try Data("---\nname: 'nested-name'\ndescription: Fixture\n---\n# Skill".utf8).write(to: skills.appendingPathComponent(".system/nested/SKILL.md"))
        try Data("---\nname: broken-without-end".utf8).write(to: skills.appendingPathComponent("broken/SKILL.md"))
        try Data(repeating: 65, count: 1_048_577).write(to: skills.appendingPathComponent("large/SKILL.md"))
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"))
        let resources = await service.discoverSkills(world: world)
        XCTAssertEqual(resources.count, 4)
        XCTAssertTrue(resources.contains { $0.name == "direct-name" && $0.state == .unchecked })
        XCTAssertTrue(resources.contains { $0.name == "nested-name" && $0.state == .unchecked })
        XCTAssertEqual(resources.filter { $0.state == .error }.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("recovery").path))
    }

    func testUnknownAndCredentialArgumentsNeverReachRecoveryOrConfig() async throws {
        let (root, source, target, originalWorld) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        var world = originalWorld; world.managedMCPNames = ["private-server"]
        let provider = FixtureConfiguration()
        let credential = "fixture-sensitive-value-not-for-export"
        await provider.set(profile: source, key: "mcp_servers", value: .object(["private-server": .object(["command": .string("fixture"), "args": .array([.string("--credential"), .string(credential)])])]))
        let recovery = root.appendingPathComponent("recovery")
        let service = SharingService(recoveryRoot: recovery, runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) }, rpc: { profile, method, params in try await provider.call(profile, method, params) })
        do { _ = try await service.apply(profile: target, world: world, allProfiles: [source, target]); XCTFail("Credential arguments must stop before changes") }
        catch { XCTAssertFalse(error.localizedDescription.contains(credential)) }
        let writes = await provider.writeCount
        XCTAssertEqual(writes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.path))
        for argument in ["--credential=value", "--unknown-option=value", "--access-key", "--header=Authorization", "unclassified-inline-value"] {
            XCTAssertThrowsError(try SharingService.validateMCP(.object(["command": .string("fixture"), "args": .array([.string(argument)])])))
        }
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["command": .string("fixture"), "args": .string("invalid inline arguments")])))
        XCTAssertThrowsError(try SharingService.validateMCP(.object(["command": .string("npx"), "args": .array([.string("@example/mcp-server"), .string("opaque-value")]) ])))
        XCTAssertNoThrow(try SharingService.validateMCP(.object(["command": .string("npx"), "args": .array([.string("-y"), .string("@example/mcp-server@1.2.3")])])))
        XCTAssertNoThrow(try SharingService.validateMCP(.object(["command": .string("fixture"), "args": .array([.string("--transport"), .string("stdio")]), "bearer_token_env_var": .string("MCP_AUTH_TOKEN") ])))
    }

    func testPluginSelectorCannotBecomeCredentialBearingCLIArgument() throws {
        for source in ["https://example.test/plugin?token=fixture", "https://user:password@example.test/plugin", "--credential=fixture", "package --secret fixture", "/private/plugin"] { XCTAssertThrowsError(try IntegrationService.validatePluginSelector(source)) }
        XCTAssertNoThrow(try IntegrationService.validatePluginSelector("example-plugin@public-marketplace"))
    }

    func testPortableExportDoesNotContainMCPRecoveryOrDefinitions() throws {
        var state = PersistedDeck()
        state.world.managedMCPNames = ["private-server"]
        state.integrations = [IntegrationStatus(id: "private-server", name: "Private server", kind: .mcp, source: "https://private.example/mcp?credential=fixture-value")]
        state.transactions = [ConfigurationTransaction(profileID: UUID(), title: "Private recovery", detail: "fixture-sensitive-content", recoveryPath: "/private/recovery/fixture-secret.json")]
        let output = String(decoding: try JSONEncoder().encode(PortableConfiguration(state: state)), as: UTF8.self)
        for forbidden in ["credential=", "fixture-value", "fixture-sensitive-content", "fixture-secret", "private.example", "managedMCPNames", "recoveryPath"] { XCTAssertFalse(output.contains(forbidden)) }
    }

    func testPluginDecodeNeverClaimsAuthOrFunctionalUse() {
        let profile = Profile(name: "Fixture", homePath: "/fixture", dataPath: "/fixture-data")
        let rows = IntegrationService.decodePlugins(.object(["marketplaces": .array([.object(["plugins": .array([.object(["id": .string("fixture@market"), "name": .string("Fixture"), "installed": .bool(true), "enabled": .bool(true)])])])])]), profile: profile)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.installed, .shared)
        XCTAssertEqual(rows.first?.authorization, .unchecked)
        XCTAssertEqual(rows.first?.functional, .unchecked)
        XCTAssertEqual(SharingService.value(in: ["plugins": .object(["fixture@market.test": .object(["enabled": .bool(true)])])], key: "plugins.\"fixture@market.test\".enabled"), .bool(true))
    }

    func testPackageMutationWaitsForEveryProfile() async throws {
        let (root, source, target, world) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let integration = IntegrationStatus(id: "fixture", name: "Fixture", kind: .plugin, source: "fixture@market")
        let service = IntegrationService(runtime: { RuntimeSnapshot(profileID: $0.id, state: $0.id == target.id ? .open : .closed) }, cli: { _, _ in throw DeckError.message("CLI must not execute with a live profile") })
        let transactions = try await service.perform(action: "install", integration: integration, profiles: [source, target], world: world)
        XCTAssertEqual(transactions.first?.state, .pending)
    }
}

private actor FixtureConfiguration {
    var configurations: [UUID: [String: JSONValue]] = [:]
    var versions: [UUID: Int] = [:]
    var readProfiles: Set<UUID> = []
    var writeCount = 0
    let wrapContrastReadback: Bool
    init(wrapContrastReadback: Bool = false) { self.wrapContrastReadback = wrapContrastReadback }
    func value(profile: Profile, key: String) -> JSONValue { SharingService.value(in: configurations[profile.id] ?? [:], key: key) }
    func set(profile: Profile, key: String, value: JSONValue) { configurations[profile.id, default: [:]][key] = value; versions[profile.id, default: 0] += 1 }
    func call(_ profile: Profile, _ method: String, _ params: JSONValue) throws -> JSONValue {
        let version = versions[profile.id, default: 0]
        if method == "config/read" {
            readProfiles.insert(profile.id)
            var values = configurations[profile.id] ?? [:]
            if wrapContrastReadback, var desktop = values["desktop"]?.object {
                for key in ["appearanceLightChromeTheme", "appearanceDarkChromeTheme"] {
                    guard var theme = desktop[key]?.object, case .number(let number) = theme["contrast"] else { continue }
                    theme["contrast"] = .object(["$serde_json::private::Number": .string(String(number))])
                    desktop[key] = .object(theme)
                }
                values["desktop"] = .object(desktop)
            }
            let config = JSONValue.object(values)
            return .object(["config": config, "layers": .array([.object(["name": .object(["type": .string("user"), "file": .string(profile.canonicalHome + "/config.toml")]), "version": .string(String(version)), "config": config])])])
        }
        guard method == "config/batchWrite", params["expectedVersion"].string == String(version), let edits = params["edits"].array else { throw DeckError.message("Fixture version mismatch") }
        var values = configurations[profile.id] ?? [:]
        for edit in edits {
            guard let key = edit["keyPath"].string else { continue }
            var parts: [String] = []; var token = ""; var quoted = false
            for character in key {
                if character == "\"" { quoted.toggle() }
                else if character == "." && !quoted { parts.append(token); token = "" }
                else { token.append(character) }
            }
            parts.append(token)
            Self.assign(&values, parts: parts, value: edit["value"])
        }
        configurations[profile.id] = values; versions[profile.id] = version + 1; writeCount += 1
        return .object([:])
    }
    private static func assign(_ root: inout [String: JSONValue], parts: [String], value: JSONValue) {
        guard let first = parts.first else { return }
        if parts.count == 1 { if value == .null { root.removeValue(forKey: first) } else { root[first] = value }; return }
        var nested = root[first]?.object ?? [:]
        assign(&nested, parts: Array(parts.dropFirst()), value: value)
        root[first] = .object(nested)
    }
}

private actor FixtureLockProbe {
    var observed: [Int] = []
    func record(_ count: Int) { observed.append(count) }
}
