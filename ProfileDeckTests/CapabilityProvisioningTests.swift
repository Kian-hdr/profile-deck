import XCTest
@testable import ProfileDeck

final class CapabilityProvisioningTests: XCTestCase {
    func testDiscoveryKeepsAuthorizationAndInstallationIndependent() {
        let servers = [
            MCPServerAuthorization(name: "signedOut", authStatus: "notLoggedIn", toolCount: 2, pluginID: "plugin"),
            MCPServerAuthorization(name: "signedIn", authStatus: "oAuth", toolCount: 0, pluginID: nil),
            MCPServerAuthorization(name: "disabled", authStatus: "oAuth", toolCount: 10, pluginID: nil)
        ]
        let configured: [String: JSONValue] = [
            "signedIn": .object([:]),
            "disabled": .object(["enabled": .bool(false)]),
            "onlyConfigured": .object([:])
        ]
        let results = CapabilityProvisioning.describeServers(configured: configured, servers: servers, isolatedOAuth: false)
        let byName = Dictionary(uniqueKeysWithValues: results.map { ($0.name, $0) })
        XCTAssertEqual(byName["onlyConfigured"]?.installation, "configured")
        XCTAssertEqual(byName["onlyConfigured"]?.discovery, "unverified")
        XCTAssertEqual(byName["disabled"]?.installation, "disabled")
        XCTAssertEqual(byName["disabled"]?.authorization, "unverified")
        XCTAssertEqual(byName["signedOut"]?.discovery, "2 tools reported")
        XCTAssertEqual(byName["signedOut"]?.authorization, "provider sign-in required")
        XCTAssertEqual(byName["signedIn"]?.authorization, "provider reports OAuth; profile isolation unverified")
        XCTAssertEqual(byName["signedIn"]?.discovery, "no tools reported")
    }

    func testDisabledDirectMCPDoesNotHideProviderConnectorWithSameName() {
        let hosted = MCPServerAuthorization(name: "gmail", authStatus: "oAuth", toolCount: 30, pluginID: "gmail@catalog")
        let items = CapabilityProvisioning.describeServers(
            configured: ["gmail": .object(["enabled": .bool(false)])], servers: [hosted], isolatedOAuth: true
        )
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items.first(where: { $0.kind == "mcp" })?.installation, "disabled")
        let connector = items.first(where: { $0.kind == "connector" })
        XCTAssertEqual(connector?.pluginID, "gmail@catalog")
        XCTAssertEqual(connector?.installation, "provider-managed")
        XCTAssertEqual(connector?.discovery, "30 tools reported")
        XCTAssertEqual(connector?.authorization, "provider reports connector OAuth")
    }

    func testOptOutPublishesStateWithoutConnectingResources() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var profile = Profile(name: "Opt-out", homePath: root.appendingPathComponent("home").path,
                              dataPath: root.appendingPathComponent("data").path)
        profile.createdByDeck = true
        profile.automaticSharing = false
        let sharing = SharingService(recoveryRoot: root.appendingPathComponent("recovery"))
        let bootstrap = try await sharing.prepareNewProfileSources(profile: profile, world: .initial)
        XCTAssertNil(bootstrap)
        let worker = CapabilityProvisioning(directory: root, sharing: sharing, runtime: {
            XCTFail("Opted-out profiles must not start provider setup")
            return RuntimeSnapshot(profileID: $0.id, state: .closed)
        })
        let complete = await worker.reconcile(profile, world: .initial, profiles: [profile])
        XCTAssertTrue(complete)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode([CapabilityProvisioning.Report].self,
            from: Data(contentsOf: root.appendingPathComponent("capability-status.json")))
        XCTAssertEqual(report.first?.items.first?.installation, "automatic setup disabled")
        XCTAssertFalse(FileManager.default.fileExists(atPath: profile.homePath))
    }

    func testSkillLinkIsIdempotentAndPreservesIndependentContent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let canonical = root.appendingPathComponent("source")
        let target = root.appendingPathComponent("target")
        let independent = root.appendingPathComponent("independent")
        for directory in [canonical.appendingPathComponent("skills"), target, independent.appendingPathComponent("skills")] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let world = SharedWorld(sourceHome: canonical.path)
        let service = SharingService(recoveryRoot: root.appendingPathComponent("recovery"),
                                     runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) })
        let profile = Profile(name: "Target", authMode: .subscription, homePath: target.path,
                              dataPath: root.appendingPathComponent("target-data").path)
        let override = Profile(name: "Independent", authMode: .subscription, homePath: independent.path,
                               dataPath: root.appendingPathComponent("independent-data").path)
        let first = try await service.reconcileSkillLink(profile: profile, world: world)
        let second = try await service.reconcileSkillLink(profile: profile, world: world)
        let conflict = try await service.reconcileSkillLink(profile: override, world: world)
        XCTAssertEqual(first, .shared)
        XCTAssertEqual(second, .shared)
        XCTAssertEqual(conflict, .conflict)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.appendingPathComponent("skills").path),
                       canonical.appendingPathComponent("skills").path)
    }
}
