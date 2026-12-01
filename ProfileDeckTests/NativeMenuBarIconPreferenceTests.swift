import XCTest
@testable import ProfileDeck

private actor MenuPreferenceProviderFixture {
    var visible = true
    var version = 1
    var writes = 0
    func call(_ profile: Profile, _ method: String, _ params: JSONValue) throws -> JSONValue {
        let configPath = URL(fileURLWithPath: profile.homePath).appendingPathComponent("config.toml").path
        switch method {
        case "config/read":
            return .object(["layers": .array([.object([
                "name": .object(["type": .string("user"), "file": .string(configPath)]),
                "version": .string("v\(version)"),
                "config": .object(["desktop": .object(["mac-menu-bar-enabled": .bool(visible)])])
            ])])])
        case "config/batchWrite":
            guard params["expectedVersion"].string == "v\(version)",
                  params["filePath"].string == configPath,
                  let edit = params["edits"].array?.first,
                  edit["keyPath"].string == "desktop.mac-menu-bar-enabled",
                  let desired = edit["value"].bool else { throw ProviderRPCError.malformed }
            visible = desired
            version += 1
            writes += 1
            try "[desktop]\nmac-menu-bar-enabled = \(desired)\n".write(toFile: configPath, atomically: true, encoding: .utf8)
            return .object(["status": .string("ok")])
        default:
            throw ProviderRPCError.unavailable
        }
    }
}

final class NativeMenuBarIconPreferenceTests: XCTestCase {
    private func fixture() throws -> (URL, Profile) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MenuBarPreference-" + UUID().uuidString)
        let home = root.appendingPathComponent("home")
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        return (root, Profile(name: "Fixture", homePath: home.path, dataPath: data.path))
    }

    func testVersionedConfigWriteAndLegacyMigrationValue() async throws {
        let (root, profile) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = URL(fileURLWithPath: profile.homePath).appendingPathComponent(".codex-global-state.json")
        try Data(#"{"mac-menu-bar-enabled":true,"other-setting":{"keep":7}}"#.utf8).write(to: legacy)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: legacy.path)
        let provider = MenuPreferenceProviderFixture()
        let service = NativeMenuBarIconPreference(
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { try await provider.call($0, $1, $2) }
        )
        XCTAssertEqual(try NativeMenuBarIconPreference.storedVisibility(for: profile), true)
        let hidden = try await service.apply(false, to: profile)
        XCTAssertEqual(hidden, .applied)
        XCTAssertEqual(try NativeMenuBarIconPreference.storedVisibility(for: profile), false)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: legacy)) as? [String: Any])
        XCTAssertEqual(object["mac-menu-bar-enabled"] as? Bool, false)
        XCTAssertEqual((object["other-setting"] as? [String: Int])?["keep"], 7)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: legacy.path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let shown = try await service.apply(true, to: profile)
        XCTAssertEqual(shown, .applied)
        XCTAssertEqual(try NativeMenuBarIconPreference.storedVisibility(for: profile), true)
        let writes = await provider.writes
        XCTAssertEqual(writes, 2)
    }

    func testRunningProfileDefersWithoutCallingProvider() async throws {
        let (root, profile) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = NativeMenuBarIconPreference(
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .open) },
            rpc: { _, _, _ in XCTFail("Running instance must not use the configuration helper"); throw ProviderRPCError.busy }
        )
        let result = try await service.apply(false, to: profile)
        XCTAssertEqual(result, .deferred)
        XCTAssertFalse(FileManager.default.fileExists(atPath: URL(fileURLWithPath: profile.homePath).appendingPathComponent("config.toml").path))
    }

    func testMalformedLegacyStateStopsBeforeConfigWrite() async throws {
        let (root, profile) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let legacy = URL(fileURLWithPath: profile.homePath).appendingPathComponent(".codex-global-state.json")
        let original = Data("not-json".utf8)
        try original.write(to: legacy)
        let provider = MenuPreferenceProviderFixture()
        let service = NativeMenuBarIconPreference(
            runtime: { RuntimeSnapshot(profileID: $0.id, state: .closed) },
            rpc: { try await provider.call($0, $1, $2) }
        )
        do { _ = try await service.apply(false, to: profile); XCTFail("Expected malformed state to stop the edit") }
        catch {
            XCTAssertEqual(try Data(contentsOf: legacy), original)
            let writes = await provider.writes
            XCTAssertEqual(writes, 0)
        }
    }
}
