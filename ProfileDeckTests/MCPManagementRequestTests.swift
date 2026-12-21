import XCTest
@testable import ProfileDeck

/// Manager-side contract tests use only a disposable registry and fictional
/// profile folders. They never launch a provider client or use account keys.
final class MCPManagementRequestTests: XCTestCase {
    @MainActor
    func testQueuedProfileEditsOrderingAndSettingsPersist() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("profile-deck-manager-request-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, first, second) = try await fixture(directory: directory)
        let queue = ClientVersionRequests(managerDirectory: directory)
        let now = Date()
        let edit = ClientVersionRequest(id: UUID(), callerID: first.id, action: .editProfile,
            profileID: second.id, createdAt: now.addingTimeInterval(-3),
            parameters: ["name": "Renamed Fixture", "color": "orange", "favorite": "true", "automaticSharing": "false"])
        let reorder = ClientVersionRequest(id: UUID(), callerID: first.id, action: .reorderProfile,
            profileID: second.id, createdAt: now.addingTimeInterval(-2),
            parameters: ["beforeProfileID": first.id.uuidString.lowercased()])
        let settings = ClientVersionRequest(id: UUID(), callerID: first.id, action: .updateSettings,
            createdAt: now.addingTimeInterval(-1),
            parameters: ["appearance": "Dark", "highContrastDark": "true", "refreshSeconds": "90"])

        for request in [edit, reorder, settings] {
            XCTAssertEqual(try queue.enqueue(request).state, .pending)
        }
        // Retrying an identical request must not execute it twice.
        XCTAssertEqual(try queue.enqueue(edit).state, .pending)
        await model.processVersionRequests()
        for request in [edit, reorder, settings] {
            let receipt = try queue.status(id: request.id, callerID: first.id)
            XCTAssertEqual(receipt.state, .succeeded, receipt.detail)
            XCTAssertEqual(try queue.enqueue(request).state, .succeeded)
        }
        try await model.flushForExit()
        let loaded = try await DeckStore(directory: directory).load()
        let stored = try XCTUnwrap(loaded)
        XCTAssertEqual(DeckLogic.manuallyOrdered(stored.profiles).map(\.id), [second.id, first.id])
        let edited = try XCTUnwrap(stored.profiles.first(where: { $0.id == second.id }))
        XCTAssertEqual(edited.name, "Renamed Fixture")
        XCTAssertEqual(edited.color, "orange")
        XCTAssertTrue(edited.favorite)
        XCTAssertFalse(edited.automaticallySharesResources)
        XCTAssertEqual(edited.homePath, second.homePath)
        XCTAssertEqual(edited.dataPath, second.dataPath)
        XCTAssertEqual(stored.settings.appearance, "Dark")
        XCTAssertTrue(stored.settings.usesHighContrastTabs)
        XCTAssertEqual(stored.settings.refreshSeconds, 90)
        XCTAssertFalse(stored.settings.launchAtLogin)
        XCTAssertFalse(stored.settings.notificationsEnabled)
    }

    @MainActor
    func testManagerRejectsUnknownProfileAndUnconfirmedRemoval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("profile-deck-manager-reject-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (model, first, second) = try await fixture(directory: directory)
        let queue = ClientVersionRequests(managerDirectory: directory)
        let now = Date()
        let invalidTarget = ClientVersionRequest(id: UUID(), callerID: first.id, action: .editProfile,
            profileID: UUID(), createdAt: now.addingTimeInterval(-2), parameters: ["name": "Not registered"])
        let unconfirmedRemoval = ClientVersionRequest(id: UUID(), callerID: first.id, action: .removeProfile,
            profileID: second.id, createdAt: now.addingTimeInterval(-1), parameters: ["confirmed": "false"])
        for request in [invalidTarget, unconfirmedRemoval] {
            _ = try queue.enqueue(request)
        }
        await model.processVersionRequests()
        for request in [invalidTarget, unconfirmedRemoval] {
            let receipt = try queue.status(id: request.id, callerID: first.id)
            XCTAssertEqual(receipt.state, .failed, receipt.detail)
            XCTAssertThrowsError(try queue.status(id: request.id, callerID: UUID()))
        }
        try await model.flushForExit()
        let loaded = try await DeckStore(directory: directory).load()
        let stored = try XCTUnwrap(loaded)
        XCTAssertEqual(Set(stored.profiles.map(\.id)), Set([first.id, second.id]))
        XCTAssertEqual(stored.profiles.first(where: { $0.id == second.id })?.name, second.name)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: second.homePath).appendingPathComponent("fixture.txt"), encoding: .utf8), "fixture only")
    }

    @MainActor
    private func fixture(directory: URL) async throws -> (AppModel, Profile, Profile) {
        var first = Profile(name: "Fixture One", homePath: directory.appendingPathComponent("first-home").path,
                            dataPath: directory.appendingPathComponent("first-data").path)
        var second = Profile(name: "Fixture Two", homePath: directory.appendingPathComponent("second-home").path,
                             dataPath: directory.appendingPathComponent("second-data").path)
        first.manualOrder = 0; second.manualOrder = 1
        first.localThreadLinksEnabled = true; second.localThreadLinksEnabled = true
        first.automaticSharing = false; second.automaticSharing = false
        for profile in [first, second] {
            for path in [profile.homePath, profile.dataPath] {
                try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            }
            try "fixture only".write(to: URL(fileURLWithPath: profile.homePath).appendingPathComponent("fixture.txt"), atomically: true, encoding: .utf8)
        }
        var deck = PersistedDeck()
        deck.profiles = [first, second]
        deck.world = SharedWorld(sourceHome: directory.appendingPathComponent("shared").path)
        deck.onboardingComplete = true
        deck.settings.launchAtLogin = false
        deck.settings.launchAtLoginInitialized = true
        deck.settings.notificationsEnabled = false
        try await DeckStore(directory: directory).save(deck, revision: 1)
        let model = AppModel(directory: directory, demo: false, loginItemService: FixtureLoginItemService())
        await model.bootstrap(startMonitoring: false)
        XCTAssertTrue(model.registryLoaded)
        return (model, first, second)
    }
}

@MainActor
private final class FixtureLoginItemService: LoginItemServicing {
    var status: LoginItemStatus = .notRegistered
    func register() throws { XCTFail("The fixture must never register a login item.") }
    func unregister() throws { XCTFail("The fixture must never unregister a login item.") }
    func openSystemSettings() { XCTFail("The fixture must never open System Settings.") }
}
