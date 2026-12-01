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
