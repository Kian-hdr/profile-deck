import XCTest
@testable import ProfileDeck

final class ClientVersionTests: XCTestCase {
    func testOfficialURLAcceptsExactVersionOnly() throws {
        XCTAssertEqual(try ClientVersionLibrary.downloadURL(version: "26.1212.42035").absoluteString,
                       "https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-26.1212.42035.zip")
        XCTAssertThrowsError(try ClientVersionLibrary.downloadURL(version: "https://example.com/app.zip"))
        XCTAssertThrowsError(try ClientVersionLibrary.downloadURL(version: "../../bad"))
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
        let saved = try await DeckStore(directory: directory).load()
        XCTAssertEqual(saved?.profiles.map(\.id), [existing.id, selected.id])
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
