import XCTest
@testable import ProfileDeck

final class StorageEfficiencyTests: XCTestCase {
    func testLegacySettingsUseStorageEfficientDefault() throws {
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DeckSettings())) as? [String: Any])
        legacy.removeValue(forKey: "namedDockCopies")
        let decoded = try JSONDecoder().decode(DeckSettings.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.namedDockCopies)
        XCTAssertFalse(decoded.usesNamedDockCopies)
    }

    func testExplicitNamedDockCopyChoicesSurviveRoundTrip() throws {
        for enabled in [true, false] {
            var settings = DeckSettings()
            settings.namedDockCopies = enabled
            let decoded = try JSONDecoder().decode(DeckSettings.self, from: JSONEncoder().encode(settings))
            XCTAssertEqual(decoded.namedDockCopies, enabled)
            XCTAssertEqual(decoded.usesNamedDockCopies, enabled)
        }
    }

    func testPruningRemovesSupersededCopiesAndPreservesOtherProfiles() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("StorageEfficiency-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: root) }
        let profile = Profile(name: "Current", homePath: root.appendingPathComponent("home").path,
                              dataPath: root.appendingPathComponent("data").path)
        let profileRoot = root.appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        let currentVersion = profileRoot.appendingPathComponent("current-signature", isDirectory: true)
        let current = currentVersion.appendingPathComponent("Current.app", isDirectory: true)
        let priorName = currentVersion.appendingPathComponent("Previous Name.app", isDirectory: true)
        let staging = currentVersion.appendingPathComponent("Current.staging-fixture.app", isDirectory: true)
        let oldVersion = profileRoot.appendingPathComponent("old-signature", isDirectory: true)
        let oldCopy = oldVersion.appendingPathComponent("Current.app", isDirectory: true)
        let unrelated = root.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
            .appendingPathComponent("other-signature/Other.app", isDirectory: true)
        for bundle in [current, priorName, staging, oldCopy, unrelated] {
            try files.createDirectory(at: bundle, withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: bundle.appendingPathComponent("marker"))
        }

        NamedClientBundle.pruneOldCopies(for: profile, keeping: current, storageRoot: root)

        XCTAssertTrue(files.fileExists(atPath: current.appendingPathComponent("marker").path))
        XCTAssertTrue(files.fileExists(atPath: unrelated.appendingPathComponent("marker").path))
        XCTAssertFalse(files.fileExists(atPath: priorName.path))
        XCTAssertFalse(files.fileExists(atPath: staging.path))
        XCTAssertFalse(files.fileExists(atPath: oldVersion.path))
    }

    func testPruningSkipsSymlinkVersionsAndPreservesTheirTargets() throws {
        let files = FileManager.default
        let fixture = files.temporaryDirectory.appendingPathComponent("StorageEfficiencyLinks-" + UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: fixture) }
        let root = fixture.appendingPathComponent("named-clients", isDirectory: true)
        let profile = Profile(name: "Current", homePath: fixture.appendingPathComponent("home").path,
                              dataPath: fixture.appendingPathComponent("data").path)
        let profileRoot = root.appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        let current = profileRoot.appendingPathComponent("current-signature/Current.app", isDirectory: true)
        let outside = fixture.appendingPathComponent("outside", isDirectory: true)
        let externalBundle = outside.appendingPathComponent("External.app", isDirectory: true)
        try files.createDirectory(at: current, withIntermediateDirectories: true)
        try files.createDirectory(at: externalBundle, withIntermediateDirectories: true)
        let marker = externalBundle.appendingPathComponent("marker")
        try Data("preserve".utf8).write(to: marker)
        let versionLink = profileRoot.appendingPathComponent("linked-signature", isDirectory: true)
        try files.createSymbolicLink(at: versionLink, withDestinationURL: outside)

        NamedClientBundle.pruneOldCopies(for: profile, keeping: current, storageRoot: root)

        XCTAssertTrue(files.fileExists(atPath: current.path))
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: versionLink.path), outside.path)
        XCTAssertEqual(try Data(contentsOf: marker), Data("preserve".utf8))
    }
}
