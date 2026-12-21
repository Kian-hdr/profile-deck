import XCTest
@testable import ProfileDeck

final class ClientVersionTests: XCTestCase {
    func testRetainedVersionOrderPersistsAndPreservesNewBuilds() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ClientVersionLibrary(managerDirectory: directory)
        func fixture(_ letter: Character, version: String, build: String) throws -> ClientBuild {
            let id = String(repeating: String(letter), count: 64)
            let folder = library.root.appendingPathComponent(id)
            let bundle = folder.appendingPathComponent("ChatGPT.app")
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            let record = ClientBuild(id: id, version: version, build: build, codexVersion: "fixture", architecture: "arm64", bundlePath: bundle.path, source: "Test fixture", verifiedAt: Date())
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("build.json"))
            return record
        }
        let newest = try fixture("a", version: "26.1215.61830", build: "46709")
        let older = try fixture("b", version: "26.1212.42035", build: "42895")
        XCTAssertEqual(try library.list().map(\.id), [newest.id, older.id])
        XCTAssertEqual(try library.saveOrder([older.id, newest.id]).map(\.id), [older.id, newest.id])
        XCTAssertEqual(try ClientVersionLibrary(managerDirectory: directory).list().map(\.id), [older.id, newest.id])
        let added = try fixture("c", version: "26.1216.12345", build: "47000")
        XCTAssertEqual(try library.list().map(\.id), [older.id, newest.id, added.id])
        XCTAssertEqual(try library.saveOrder([newest.id, older.id]).map(\.id), [newest.id, older.id, added.id])
    }

    func testModelVersionReorderWritesMostRecentOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ClientVersionLibrary(managerDirectory: root)
        let ids = [String(repeating: "a", count: 64), String(repeating: "b", count: 64), String(repeating: "c", count: 64)]
        for (index, id) in ids.enumerated() {
            let folder = library.root.appendingPathComponent(id)
            let app = folder.appendingPathComponent("ChatGPT.app")
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let record = ClientBuild(id: id, version: "26.1215.6183\(3-index)", build: "\(3-index)", codexVersion: "fixture", architecture: "arm64", bundlePath: app.path, source: "Fixture", verifiedAt: Date())
            try JSONEncoder().encode(record).write(to: folder.appendingPathComponent("build.json"))
        }
        let model = await MainActor.run { AppModel(directory: root, demo: false) }
        await model.refreshClientBuilds()
        await MainActor.run {
            model.reorderClientVersions(moving: ids[0], before: nil)
            model.reorderClientVersions(moving: ids[2], before: ids[1])
            XCTAssertEqual(model.clientBuilds.map(\.id), [ids[2], ids[1], ids[0]])
        }
        for _ in 0..<100 {
            if try library.list().map(\.id) == [ids[2], ids[1], ids[0]] { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(try library.list().map(\.id), [ids[2], ids[1], ids[0]])
    }

    func testOfficialURLAcceptsExactVersionOnly() throws {
        XCTAssertEqual(try ClientVersionLibrary.downloadURL(version: "26.1212.42035").absoluteString,
                       "https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-26.1212.42035.zip")
        XCTAssertThrowsError(try ClientVersionLibrary.downloadURL(version: "https://example.com/app.zip"))
        XCTAssertThrowsError(try ClientVersionLibrary.downloadURL(version: "../../bad"))
    }

    func testOfficialFeedAndClosestVersionSuggestions() throws {
        let versions = ClientVersionLibrary.recentVersions(in: "<item>https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-26.1215.61830.zip</item><item>https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-26.1212.42035.zip</item><item>https://example.com/ChatGPT-darwin-arm64-26.1219.11111.zip</item>")
        XCTAssertEqual(versions, ["26.1215.61830", "26.1212.42035"])
        XCTAssertEqual(ClientVersionLibrary.suggestions(versions, query: "26.1212").first, "26.1212.42035")
        XCTAssertEqual(ClientVersionLibrary.suggestions(versions, query: "Latest").first, "26.1215.61830")
    }

    func testRecoveryCopiesProfileDataAndSymlinks() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let profile = Profile(name: "Fixture", homePath: root.appendingPathComponent("home").path, dataPath: root.appendingPathComponent("data").path)
        let home = URL(fileURLWithPath: profile.canonicalHome), data = URL(fileURLWithPath: profile.canonicalData)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        try "chat evidence".write(to: home.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)
        try "profile data".write(to: data.appendingPathComponent("state.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(atPath: home.appendingPathComponent("shared").path, withDestinationPath: "../data")
        let sqlite = try await ProcessRunner.run(executable: "/usr/bin/sqlite3", arguments: [home.appendingPathComponent("state_5.sqlite").path, "create table threads(id text); insert into threads values ('fixture');"])
        XCTAssertEqual(sqlite.exitCode, 0)
        let backup = try await ProfileVersionBackup.create(for: profile, selectedVersion: "latest", managerDirectory: root.appendingPathComponent("manager"))
        XCTAssertEqual(try String(contentsOf: backup.appendingPathComponent("home/session.jsonl"), encoding: .utf8), "chat evidence")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: backup.appendingPathComponent("home/shared").path), "../data")
        XCTAssertEqual(try String(contentsOf: backup.appendingPathComponent("data/state.txt"), encoding: .utf8), "profile data")
        XCTAssertTrue(FileManager.default.fileExists(atPath: backup.appendingPathComponent("recovery.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent("state_5.sqlite").path))
    }

    func testVersionRequestOwnershipAndIdempotency() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = ClientVersionRequests(managerDirectory: directory)
        let caller = UUID()
        let request = ClientVersionRequest(id: UUID(), callerID: caller, action: .create, versionID: "fixture", name: "Test", createdAt: Date())
        XCTAssertEqual(try queue.enqueue(request).state, .pending)
        var retry = request; retry.createdAt = Date()
        XCTAssertEqual(try queue.enqueue(retry).request, request)
        XCTAssertThrowsError(try queue.status(id: request.id, callerID: UUID()))
        var other = request; other.name = "Another"
        XCTAssertThrowsError(try queue.enqueue(other))
        XCTAssertEqual(try queue.claimNext(), request)
        XCTAssertNil(try queue.claimNext())
        let target = UUID()
        try queue.finish(request, succeeded: true, detail: "Created", profileID: target)
        XCTAssertEqual(try queue.status(id: request.id, callerID: caller).profileID, target)
        XCTAssertEqual(try queue.enqueue(retry).state, .succeeded)
    }

    func testExpiredRequestDoesNotLaunchOnManagerRestart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let queue = ClientVersionRequests(managerDirectory: directory)
        let request = ClientVersionRequest(id: UUID(), callerID: UUID(), action: .open, profileID: UUID(), createdAt: Date().addingTimeInterval(-121))
        _ = try queue.enqueue(request)
        XCTAssertNil(try queue.claimNext())
        XCTAssertEqual(try queue.status(id: request.id, callerID: request.callerID).state, .failed)
    }

    @MainActor func testRetainedSignedBuildAndFreshProfileRegistration() async throws {
        guard let source = ProcessInfo.processInfo.environment["PROFILE_DECK_VERSION_TEST_APP"] else {
            throw XCTSkip("Set PROFILE_DECK_VERSION_TEST_APP to a verified desktop bundle for the opt-in integration test.")
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var safeToRemove = true
        defer { if safeToRemove { try? FileManager.default.removeItem(at: directory) } }
        let library = ClientVersionLibrary(managerDirectory: directory)
        let build = try await Task.detached { try library.retain(URL(fileURLWithPath: source), source: "Signed integration fixture") }.value
        XCTAssertEqual(build.qualification, .untested)
        XCTAssertEqual(try library.list().map(\.id), [build.id])
        let updated = try library.qualify(id: build.id, status: .limited, note: "Signature and metadata verified; behavior not tested.")
        XCTAssertEqual(updated.qualification, .limited)
        XCTAssertEqual(try library.build(id: build.id).qualificationNote, updated.qualificationNote)
        let model = AppModel(directory: directory, demo: false)
        let existing = Profile(name: "Existing", homePath: directory.appendingPathComponent("existing-home").path, dataPath: directory.appendingPathComponent("existing-data").path)
        model.deck.profiles = [existing]
        let selected = try await model.addProfile(name: "Isolated version", authMode: .subscription, homePath: "", dataPath: "", adoptExisting: false, automaticSharing: false, clientVersionID: build.id)
        XCTAssertEqual(selected.appPath, build.bundlePath)
        XCTAssertEqual(selected.clientVersionID, build.id)
        XCTAssertNotEqual(selected.canonicalHome, existing.canonicalHome)
        XCTAssertEqual(model.deck.profiles.first, existing)
        try await model.selectVersion(for: selected.id, retainedID: nil)
        XCTAssertEqual(model.deck.profiles.last?.pendingClientVersion, "latest")
        XCTAssertEqual(model.deck.profiles.last?.appPath, build.bundlePath)
        try await model.selectVersion(for: selected.id, retainedID: build.id)
        XCTAssertNil(model.deck.profiles.last?.pendingClientVersion)
        let saved = try await DeckStore(directory: directory).load()
        XCTAssertEqual(saved?.profiles.map(\.id), [existing.id, selected.id])
        // Switch a previously registered profile while preserving its original data paths.
        let existingHome = URL(fileURLWithPath: existing.canonicalHome), existingData = URL(fileURLWithPath: existing.canonicalData)
        try FileManager.default.createDirectory(at: existingHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: existingData, withIntermediateDirectories: true)
        let fictionalAccount = existingHome.appendingPathComponent("fixture-account.json")
        try "synthetic-account".write(to: fictionalAccount, atomically: true, encoding: .utf8)
        try await model.selectVersion(for: existing.id, retainedID: build.id)
        let pending = try XCTUnwrap(model.deck.profiles.first(where: { $0.id == existing.id }))
        XCTAssertEqual(pending.appPath, existing.appPath)
        let switched = try await model.applyPendingVersion(pending)
        XCTAssertEqual(switched.id, existing.id)
        XCTAssertEqual(switched.canonicalHome, existing.canonicalHome)
        XCTAssertEqual(switched.canonicalData, existing.canonicalData)
        XCTAssertEqual(switched.clientVersionID, build.id)
        XCTAssertNil(switched.pendingClientVersion)
        XCTAssertEqual(try String(contentsOf: fictionalAccount, encoding: .utf8), "synthetic-account")
        if ProcessInfo.processInfo.environment["PROFILE_DECK_VERSION_LAUNCH_TEST"] == "1" {
            let adapter = NativeAdapter()
            safeToRemove = false
            let snapshot: RuntimeSnapshot
            do { snapshot = try await adapter.open(profile: selected) }
            catch {
                if (await adapter.inspect(profile: selected)).state == .open { try? await adapter.quit(profile: selected) }
                safeToRemove = (await adapter.inspect(profile: selected)).state == .closed
                throw error
            }
            XCTAssertEqual(snapshot.state, .open)
            XCTAssertEqual(snapshot.clientVersionMatches, true)
            let pid = try XCTUnwrap(snapshot.pid)
            let identity = try XCTUnwrap(NativeAdapter.readIdentity(pid: pid))
            XCTAssertEqual(identity.home, selected.canonicalHome)
            XCTAssertEqual(identity.data, selected.canonicalData)
            let actual = URL(fileURLWithPath: identity.executable).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            XCTAssertEqual(try ClientVersionLibrary.codeIdentity(actual), build.id)
            try await adapter.quit(profile: selected)
            safeToRemove = NativeAdapter.processHasExited(identity)
            XCTAssertTrue(safeToRemove)
            let runtime = ProfileRuntimePaths.root.appendingPathComponent(selected.id.uuidString.lowercased())
            let copies = NamedClientBundle.root.appendingPathComponent(selected.id.uuidString.lowercased())
            if safeToRemove {
                try? FileManager.default.removeItem(at: runtime)
                try? FileManager.default.removeItem(at: copies)
            }
        }
    }
}
