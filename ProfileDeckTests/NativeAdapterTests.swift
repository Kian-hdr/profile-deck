import XCTest
import AppKit
@testable import ProfileDeck

final class NativeAdapterTests: XCTestCase {
    func testEnvironmentExcludesOtherProfileEndpointsAndKeys() {
        let result = ProcessRunner.profileEnvironment(home: "/fixture/profile", inherited: [
            "PATH": "/usr/bin", "CODEX_HOME": "/wrong", "CODEX_RPC_ENDPOINT": "private",
            "OPENAI_API_KEY": "fixture-secret", "OPENAI_BASE_URL": "https://invalid.example", "LANG": "en_US.UTF-8",
            "OPENAI_ORGANIZATION": "fixture-org", "OPENAI_PROJECT": "fixture-project",
            "OPENAI_API_BASE": "https://invalid.example/alternate", "OPENAI_FUTURE_OVERRIDE": "fixture",
            "AZURE_OPENAI_API_KEY": "fixture-azure-secret", "AZURE_OPENAI_ENDPOINT": "https://invalid.example/azure",
            "AZURE_OPENAI_API_VERSION": "fixture-version"
        ])
        XCTAssertEqual(result["CODEX_HOME"], "/fixture/profile")
        XCTAssertEqual(result["PATH"], "/usr/bin")
        XCTAssertEqual(result["LANG"], "en_US.UTF-8")
        XCTAssertNil(result["CODEX_RPC_ENDPOINT"])
        XCTAssertNil(result["OPENAI_API_KEY"])
        XCTAssertNil(result["OPENAI_BASE_URL"])
        XCTAssertFalse(result.keys.contains { $0.hasPrefix("OPENAI_") || $0.hasPrefix("AZURE_OPENAI_") })
    }

    func testLockPIDParsingRejectsInvalidIdentifiers() {
        XCTAssertEqual(NativeAdapter.pidFromLock("my-mac-12345"), 12345)
        XCTAssertNil(NativeAdapter.pidFromLock("my-mac-0"))
        XCTAssertNil(NativeAdapter.pidFromLock("hostname-not-a-pid"))
        XCTAssertNil(NativeAdapter.pidFromLock("host-99999999999999999"))
    }

    func testProfileLockContentionPreservesOwnerAndReleasesCleanly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckLockTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var owner: ProfileOperationLock? = try ProfileOperationLock(home: directory.path)
        try withExtendedLifetime(owner) {
            for _ in 0..<20 { XCTAssertThrowsError(try ProfileOperationLock(home: directory.path)) }
        }
        owner = nil
        XCTAssertNoThrow(try ProfileOperationLock(home: directory.path))
    }

    func testKernelArgumentsResolveOnlyMatchingProfilePaths() throws {
        let data = kernelFixture(arguments: ["/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", "--user-data-dir=/tmp/deck-data"],
                                 environment: ["CODEX_HOME=/tmp/deck-home", "OPENAI_API_KEY=fixture-secret"])
        let result = try XCTUnwrap(NativeAdapter.profilePaths(argumentBuffer: data))
        XCTAssertEqual(result.home, NativeAdapter.canonical("/tmp/deck-home"))
        XCTAssertEqual(result.data, NativeAdapter.canonical("/tmp/deck-data"))
    }

    func testKernelEnvironmentIsolationAndSpacedArguments() throws {
        let data = kernelFixture(arguments: ["/Applications/ChatGPT.app/Contents/MacOS/ChatGPT", "--user-data-dir", "/tmp/deck with spaces"],
                                 environment: ["CODEX_HOME=/tmp/deck-home", "CODEX_ELECTRON_USER_DATA_PATH=/tmp/other"])
        let result = try XCTUnwrap(NativeAdapter.profilePaths(argumentBuffer: data))
        XCTAssertEqual(result.data, NativeAdapter.canonical("/tmp/deck with spaces"))
    }

    func testKernelEnvironmentDataPathWithoutLaunchOverride() throws {
        let data = kernelFixture(arguments: ["app", "unrelated", "--user-data-dir"],
                                 environment: ["CODEX_HOME=/tmp/home", "CODEX_ELECTRON_USER_DATA_PATH=/tmp/data"])
        let result = try XCTUnwrap(NativeAdapter.profilePaths(argumentBuffer: data))
        XCTAssertEqual(result.home, NativeAdapter.canonical("/tmp/home"))
        XCTAssertEqual(result.data, NativeAdapter.canonical("/tmp/data"))
    }

    func testMalformedKernelArgumentsFailClosed() {
        XCTAssertNil(NativeAdapter.profilePaths(argumentBuffer: Data()))
        XCTAssertNil(NativeAdapter.profilePaths(argumentBuffer: Data([255, 255, 255, 255, 0])))
        let data = kernelFixture(arguments: ["app"], environment: ["CODEX_HOME=relative"])
        XCTAssertNil(NativeAdapter.profilePaths(argumentBuffer: data))
    }

    func testProfilePathsMustBeDistinctAndAbsolute() {
        XCTAssertThrowsError(try NativeAdapter.validatePaths(Profile(name: "bad", homePath: "/tmp/shared", dataPath: "/tmp/shared")))
        XCTAssertThrowsError(try NativeAdapter.validatePaths(Profile(name: "bad", homePath: "/tmp/shared", dataPath: "/tmp/shared/nested")))
        XCTAssertThrowsError(try NativeAdapter.validatePaths(Profile(name: "bad", homePath: "relative", dataPath: "/tmp/data")))
    }

    func testNamedClientExecutableBelongsOnlyToItsProfile() {
        let owner = Profile(name: "Personal", homePath: "/tmp/owner-home", dataPath: "/tmp/owner-data")
        let other = Profile(name: "Alpha", homePath: "/tmp/other-home", dataPath: "/tmp/other-data")
        let original = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
        let named = NamedClientBundle.root.appendingPathComponent(owner.id.uuidString.lowercased())
            .appendingPathComponent("signed-version/Personal.app/Contents/MacOS/ChatGPT").path
        XCTAssertTrue(NamedClientBundle.contains(executable: named, for: owner, originalExecutable: original))
        XCTAssertFalse(NamedClientBundle.contains(executable: named, for: other, originalExecutable: original))
        XCTAssertFalse(NamedClientBundle.contains(executable: named + "-helper", for: owner, originalExecutable: original))
    }

    func testJSONPreservesNullAndNestedConfigTypes() throws {
        let value: JSONValue = .object(["edits": .array([.object(["keyPath": .string("features.example"), "value": .bool(false)])]), "expectedVersion": .null])
        XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value)), value)
        XCTAssertEqual(value["edits"].array?.first?["value"].bool, false)
    }

    func testProcessReceivesStdinWithoutShellExpansion() async throws {
        let payload = Data("$(do-not-expand) `literal`\n".utf8)
        let result = try await ProcessRunner.run(executable: "/bin/cat", stdin: payload)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(result.stdout, payload)
        XCTAssertTrue(result.stderr.isEmpty)
    }

    func testProcessOutputIsBounded() async throws {
        let result = try await ProcessRunner.run(executable: "/usr/bin/printf", arguments: ["%10000s", "x"], maximumOutputBytes: 128)
        XCTAssertEqual(result.stdout.count, 128)
        XCTAssertTrue(result.truncated)
    }

    func testProcessTimeoutStopsOnlyItsOwnHelper() async {
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sleep", arguments: ["3"], timeout: 0.05)
            XCTFail("Expected timeout")
        } catch ProcessRunnerError.timeout { }
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testProcessCancellation() async {
        let task = Task { try await ProcessRunner.run(executable: "/bin/sleep", arguments: ["3"]) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch ProcessRunnerError.cancelled { }
        catch { XCTFail("Unexpected error: \(error)") }
    }

    func testTimeoutAlsoStopsHelperDescendants() async throws {
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckDescendantTest-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        do {
            _ = try await ProcessRunner.run(executable: "/bin/sh", arguments: [
                "-c", "(trap '' TERM; /bin/sleep 0.5; /usr/bin/touch \"$1\") & wait", "fixture", marker.path
            ], timeout: 0.05)
            XCTFail("Expected timeout")
        } catch ProcessRunnerError.timeout { }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path), "A child escaped helper timeout cleanup")
    }

    func testMissingAppAndUsageNeverInventTelemetry() async {
        let profile = Profile(name: "Fixture", homePath: "/nonexistent/profile-deck-fixture/home", dataPath: "/nonexistent/profile-deck-fixture/data", appPath: "/nonexistent/ProfileDeckFixture.app")
        let adapter = NativeAdapter()
        let snapshot = await adapter.inspect(profile: profile)
        XCTAssertEqual(snapshot.state, .unknown)
        XCTAssertNil(snapshot.pid)
        XCTAssertFalse(snapshot.capabilities.contains { $0.id == "taskStatus" && $0.available })
        let usage = await adapter.usage(profile: profile)
        XCTAssertNotNil(usage.error)
        XCTAssertTrue(usage.windows.isEmpty)
    }

    @MainActor func testRuntimeReconciliationClearsStaleOpenState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckRuntimeTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Fixture.app")
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: String] = ["CFBundleIdentifier": "com.openai.codex", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))
        let profile = Profile(name: "Fixture", homePath: root.appendingPathComponent("home").path,
                              dataPath: root.appendingPathComponent("data").path, appPath: app.path)
        try FileManager.default.createDirectory(atPath: profile.dataPath, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: profile.dataPath + "/SingletonLock",
            withDestinationPath: "fixture-\(ProcessInfo.processInfo.processIdentifier)")
        let model = AppModel(directory: root.appendingPathComponent("manager"), demo: false)
        model.deck.profiles = [profile]
        model.runtime[profile.id] = RuntimeSnapshot(profileID: profile.id, state: .open)

        await model.refreshRuntime()

        XCTAssertEqual(model.runtime[profile.id]?.state, .closed)
        XCTAssertNil(model.runtime[profile.id]?.pid)
    }

    @MainActor func testFreshManagerRediscoversAnAlreadyRunningIsolatedClient() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("ProfileDeckRelaunchTests-" + UUID().uuidString)
        let app = root.appendingPathComponent("Fixture.app")
        let binaries = app.appendingPathComponent("Contents/MacOS")
        let home = root.appendingPathComponent("running-home")
        let data = root.appendingPathComponent("running-data")
        let manager = root.appendingPathComponent("manager")
        let process = Process()
        defer {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            try? files.removeItem(at: root)
        }
        for directory in [binaries, home, data, manager] {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let executable = binaries.appendingPathComponent("Fixture")
        try files.copyItem(at: URL(fileURLWithPath: "/bin/sleep"), to: executable)
        let info = ["CFBundleIdentifier": "com.openai.codex", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"))

        var running = Profile(name: "Open fixture", homePath: home.path, dataPath: data.path, appPath: app.path)
        var closed = Profile(name: "Closed fixture", homePath: root.appendingPathComponent("closed-home").path,
                             dataPath: root.appendingPathComponent("closed-data").path, appPath: app.path)
        running.localThreadLinksEnabled = false
        closed.localThreadLinksEnabled = false
        running.automaticSharing = false
        closed.automaticSharing = false
        process.executableURL = executable
        process.arguments = ["30"]
        process.environment = ["CODEX_HOME": running.homePath, "CODEX_ELECTRON_USER_DATA_PATH": running.dataPath]
        try process.run()
        let pid = process.processIdentifier
        try files.createSymbolicLink(atPath: data.appendingPathComponent("SingletonLock").path,
                                     withDestinationPath: "fixture-host-\(pid)")

        let store = DeckStore(directory: manager)
        var registry = PersistedDeck()
        registry.profiles = [closed, running]
        registry.settings.launchAtLogin = false
        try await store.save(registry, revision: 1)
        let freshManager = AppModel(directory: manager, demo: false, loginItemService: FixtureLoginItemService())
        defer { freshManager.stopMonitoring() }
        XCTAssertTrue(freshManager.runtime.isEmpty)

        await freshManager.bootstrap()
        for _ in 0..<40 where freshManager.runtime[running.id] == nil {
            try await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(freshManager.registryLoaded)
        XCTAssertEqual(freshManager.runtime[closed.id]?.state, .closed)
        XCTAssertNil(freshManager.runtime[closed.id]?.pid)
        XCTAssertEqual(freshManager.runtime[running.id]?.state, .open)
        XCTAssertEqual(freshManager.runtime[running.id]?.pid, pid)
        XCTAssertTrue(process.isRunning)
        try await freshManager.prepareForQuit()
        XCTAssertTrue(process.isRunning)
    }

    func testRuntimeDisplayIgnoresPollTimestampsButNotWindowChanges() {
        let id = UUID()
        let previous = RuntimeSnapshot(profileID: id, state: .open,
            windows: [NativeWindow(id: 1, title: "Fixture")],
            capabilities: [Capability(id: "usage", available: true, detail: "Reported")])
        var next = previous
        next.checkedAt = previous.checkedAt.addingTimeInterval(5)
        next.capabilities[0].checkedAt = next.checkedAt
        XCTAssertTrue(next.hasSameDisplayState(as: previous))
        next.windows[0].title = "New window title"
        XCTAssertFalse(next.hasSameDisplayState(as: previous))
    }

    @MainActor func testNamedSignedClientLaunchAndQuitWithDisposableProfile() async throws {
        guard FileManager.default.fileExists(atPath: "/tmp/profile-deck-live-named-client-opt-in") else {
            throw XCTSkip("Opt-in live test; never starts the provider during the synthetic suite.")
        }
        let source = "/Applications/ChatGPT.app"
        guard FileManager.default.fileExists(atPath: source) else { throw XCTSkip("Official client unavailable.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ProfileDeckNamedClient-" + UUID().uuidString)
        let home = root.appendingPathComponent("home"), data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let profile = Profile(name: "Dock Label Fixture", homePath: home.path, dataPath: data.path, appPath: source)
        let named = try await NamedClientBundle.prepare(for: profile)
        XCTAssertEqual(named.lastPathComponent, "Dock Label Fixture.app")
        let model = AppModel(directory: root.appendingPathComponent("manager"), demo: false)
        model.deck.profiles = [profile]
        model.startRuntimeMonitoring()
        defer { model.stopMonitoring() }
        let adapter = NativeAdapter()
        let opened = try await adapter.open(profile: profile, namedDockCopies: true)
        XCTAssertEqual(opened.state, .open)
        let pid = try XCTUnwrap(opened.pid)
        XCTAssertEqual(NSRunningApplication(processIdentifier: pid)?.bundleURL?.path, named.path)
        await model.refreshRuntime()
        XCTAssertEqual(model.runtime[profile.id]?.state, .open)
        let identity = try XCTUnwrap(NativeAdapter.readIdentity(pid: pid))
        let mismatched = NativeProcessIdentity(pid: pid, start: "different-start", executable: identity.executable,
                                              home: identity.home, data: identity.data)
        do {
            try await adapter.quit(profile: profile, force: mismatched)
            XCTFail("Force Quit must reject a replacement process")
        } catch {
            XCTAssertFalse(NativeAdapter.processHasExited(identity))
        }
        model.requestQuit(profile)
        XCTAssertEqual(model.processState(for: profile.id), .closing)
        model.activateProfile(profile)
        XCTAssertEqual(model.processState(for: profile.id), .closing)
        for _ in 0..<90 where model.processState(for: profile.id) == .closing {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(NativeAdapter.processHasExited(identity))
        var closed = await adapter.inspect(profile: profile)
        for _ in 0..<20 where closed.state != .closed {
            try await Task.sleep(for: .milliseconds(250))
            closed = await adapter.inspect(profile: profile)
        }
        XCTAssertEqual(closed.state, .closed)
        for _ in 0..<24 where model.runtime[profile.id]?.state != .closed {
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertEqual(model.runtime[profile.id]?.state, .closed, "Workspace exit notification should reconcile the tab and menu state")

        let reopened = try await adapter.open(profile: profile, namedDockCopies: true)
        let reopenedPID = try XCTUnwrap(reopened.pid)
        let reopenedIdentity = try XCTUnwrap(NativeAdapter.readIdentity(pid: reopenedPID))
        try await adapter.quit(profile: profile, force: reopenedIdentity)
        XCTAssertTrue(NativeAdapter.processHasExited(reopenedIdentity))
        try FileManager.default.removeItem(at: root)
        try FileManager.default.removeItem(at: NamedClientBundle.root.appendingPathComponent(profile.id.uuidString.lowercased()))
        try FileManager.default.removeItem(at: ProfileRuntimePaths.root.appendingPathComponent(profile.id.uuidString.lowercased()))
    }

    func testAdministrationRejectsTaskOwnershipAndTokenRefreshBeforeStartingHelper() async {
        let profile = Profile(name: "Fixture", homePath: "/nonexistent/deck-fixture/home", dataPath: "/nonexistent/deck-fixture/data")
        let rpc = ProviderRPC(profile: profile)
        for (method, params) in [("thread/resume", JSONValue.object([:])), ("account/read", JSONValue.object(["refreshToken": .bool(true)]))] {
            do { _ = try await rpc.call(method: method, params: params); XCTFail("Expected unavailable") }
            catch ProviderRPCError.unavailable { }
            catch { XCTFail("Unexpected error: \(error)") }
        }
        await rpc.close()
    }

    private func kernelFixture(arguments: [String], environment: [String]) -> Data {
        var count = Int32(arguments.count)
        var result = withUnsafeBytes(of: &count) { Data($0) }
        result.append(Data("/Applications/ChatGPT.app/Contents/MacOS/ChatGPT\0\0\0".utf8))
        for entry in arguments + environment { result.append(Data(entry.utf8)); result.append(0) }
        return result
    }
}

@MainActor
private final class FixtureLoginItemService: LoginItemServicing {
    let status: LoginItemStatus = .notRegistered

    func register() throws { XCTFail("A runtime fixture must not register a login item") }
    func unregister() throws { XCTFail("A runtime fixture must not unregister a login item") }
    func openSystemSettings() { XCTFail("A runtime fixture must not open System Settings") }
}
