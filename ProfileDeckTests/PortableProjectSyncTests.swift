import XCTest
import SQLite3
@testable import ProfileDeck

final class PortableProjectSyncTests: XCTestCase {
    private func project(_ id: String, _ name: String, _ paths: [String], _ metadata: [String: String] = [:]) -> PortableProject {
        PortableProject(id: id, name: name, roots: paths, metadata: metadata)
    }

    func testUniqueRootSetMatchesIndependentIDAndPreservesSourceRootOrder() {
        let source = project("source", "Shared", ["/tmp/b", "/tmp/a"], ["appearance.color": "black"])
        let target = project("target", "Previous", ["/tmp/a", "/tmp/b"], ["codex.targetOwned": "preserved"])
        XCTAssertEqual(PortableProjectSync.match(source, source: [source], target: [target]), .existing(target))
        let desired = target.applying(source)
        XCTAssertEqual(desired.id, "target")
        XCTAssertEqual(desired.name, "Shared")
        XCTAssertEqual(desired.roots, ["/tmp/b", "/tmp/a"])
        XCTAssertEqual(desired.metadata, ["appearance.color": "black", "codex.targetOwned": "preserved"])
        XCTAssertEqual(desired.applying(source), desired)
    }

    func testDuplicateRootSetUsesExactNameOrReportsConflict() {
        let first = project("a", "One", ["/tmp/shared"])
        let second = project("b", "Two", ["/tmp/shared"])
        let target = project("target", "Two", ["/tmp/shared"])
        XCTAssertEqual(PortableProjectSync.match(second, source: [first, second], target: [target]), .existing(target))
        XCTAssertEqual(PortableProjectSync.match(first, source: [first, second], target: [target]), .create)
        let ambiguous = project("ambiguous", "Something else", ["/tmp/shared"])
        XCTAssertEqual(PortableProjectSync.match(first, source: [first, second], target: [ambiguous]), .conflict)
        let duplicate = project("duplicate", "One", ["/tmp/shared"])
        XCTAssertEqual(PortableProjectSync.match(first, source: [first, duplicate], target: []), .conflict)
    }

    func testFolderAdditionRecognizesUniqueExistingProject() {
        let incoming = project("source", "Shared", ["/tmp/a", "/tmp/b"])
        let existing = project("target", "Shared", ["/tmp/a"])
        XCTAssertEqual(PortableProjectSync.match(incoming, source: [incoming], target: [existing]), .existing(existing))
        let another = project("other", "Different", ["/tmp/b"])
        XCTAssertEqual(PortableProjectSync.match(incoming, source: [incoming], target: [another]), .create)
    }

    func testOnlyClosedTargetIsEligible() {
        XCTAssertTrue(PortableProjectSync.targetIsEligible(state: .closed))
        for state: ProcessState in [.open, .launching, .closing, .unknown, .unresponsive] {
            XCTAssertFalse(PortableProjectSync.targetIsEligible(state: state))
        }
    }

    func testSharedOrderRetainsTargetOnlySlotsAndIsIdempotent() {
        let existing = ["private1", "targetB", "private2", "targetA", "private3"]
        let expected = ["private1", "targetA", "private2", "targetB", "private3"]
        XCTAssertEqual(PortableProjectSync.desiredOrder(current: existing, selected: ["targetA", "targetB"]), expected)
        XCTAssertEqual(PortableProjectSync.desiredOrder(current: expected, selected: ["targetA", "targetB"]), expected)
        XCTAssertEqual(PortableProjectSync.desiredOrder(current: existing, selected: []), existing)
    }

    func testOnlyValidatedSourceAppearanceTransfersAndTargetMetadataSurvives() {
        let source = project("source", "Shared", ["/tmp/a"], [
            "appearance.color": "black", "appearance.marker": #"{"kind":"icon","icon":"folder"}"#,
            "codex.chatGptBacking": "source-private"
        ])
        let target = project("target", "Shared", ["/tmp/a"], ["codex.chatGptBacking": "target-private"])
        let desired = target.applying(source)
        XCTAssertEqual(desired.metadata["codex.chatGptBacking"], "target-private")
        XCTAssertTrue(PortableProjectSync.validAppearance(key: "appearance.marker", value: #"{"kind":"icon","icon":"folder"}"#))
        XCTAssertFalse(PortableProjectSync.validAppearance(key: "appearance.marker", value: #"{"kind":"icon","icon":"https://example.test"}"#))
        XCTAssertFalse(PortableProjectSync.validAppearance(key: "appearance.color", value: "text with spaces"))
        XCTAssertNil(PortableProjectSync.normalizedRoot("relative/path"))
        XCTAssertEqual(PortableProjectSync.normalizedRoot("/tmp/a/../b"), "/tmp/b")
    }

    func testIdempotencyKeyIsStableAndScoped() {
        let source = UUID(), target = UUID()
        let key = PortableProjectSync.idempotencyKey(sourceID: source, targetID: target, projectID: "a")
        XCTAssertEqual(key, PortableProjectSync.idempotencyKey(sourceID: source, targetID: target, projectID: "a"))
        XCTAssertNotEqual(key, PortableProjectSync.idempotencyKey(sourceID: source, targetID: target, projectID: "b"))
        XCTAssertNotEqual(key, PortableProjectSync.idempotencyKey(sourceID: source, targetID: UUID(), projectID: "a"))
        XCTAssertTrue(key.hasPrefix("profile-deck-"))
    }

    func testRPCPolicyRejectsDeletionImportThreadAndUnexpectedCreateMetadata() {
        let read: JSONValue = .object(["sortKey": .string("position"), "sortDirection": .string("asc"), "limit": .number(100)])
        XCTAssertTrue(ProviderRPC.permits(method: "project/list", params: read, purpose: .projectRead))
        for method in ["project/delete", "project/import", "thread/project/update", "account/read"] {
            XCTAssertFalse(ProviderRPC.permits(method: method, params: .object([:]), purpose: .projectConfiguration))
        }
        let move: JSONValue = .object(["projectId": .string("target"), "beforeProjectId": .null])
        XCTAssertTrue(ProviderRPC.permits(method: "project/move", params: move, purpose: .projectConfiguration))
        XCTAssertFalse(ProviderRPC.permits(method: "project/move", params: move, purpose: .projectRead))
        let create: JSONValue = .object([
            "idempotencyKey": .string("key"), "name": .string("fixture"),
            "roots": .array([.object(["path": .string("/tmp/project")])]),
            "metadata": .object(["codex.chatGptBacking": .string("fixture-foreign")])
        ])
        XCTAssertFalse(ProviderRPC.permits(method: "project/create", params: create, purpose: .projectConfiguration))
    }

    func testLiveCatalogueReadsWALSnapshotAndOmitsPrivateMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(directory.appendingPathComponent("state_5.sqlite").path, &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        let sql = """
            PRAGMA journal_mode=WAL;
            CREATE TABLE projects(id TEXT PRIMARY KEY, name TEXT, metadata TEXT, position INTEGER);
            CREATE TABLE project_roots(project_id TEXT, position INTEGER, path TEXT, PRIMARY KEY(project_id, position));
            INSERT INTO projects VALUES('b','Second','{"codex.chatGptBacking":"fixture-private"}',2);
            INSERT INTO projects VALUES('a','First','{"appearance.color":"black","codex.chatGptBacking":"fixture-private"}',1);
            INSERT INTO project_roots VALUES('a',1,'/tmp/b');
            INSERT INTO project_roots VALUES('a',0,'/tmp/a');
            INSERT INTO project_roots VALUES('b',0,'/tmp/c');
            """
        XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK)
        let projects = try PortableProjectSync.readOpenCatalogue(home: directory.resolvingSymlinksInPath().path)
        XCTAssertEqual(projects, [project("a", "First", ["/tmp/a", "/tmp/b"], ["appearance.color": "black"]),
                                  project("b", "Second", ["/tmp/c"])])
        XCTAssertEqual(sqlite3_exec(database, "BEGIN; UPDATE projects SET name='Uncommitted' WHERE id='a';", nil, nil, nil), SQLITE_OK)
        XCTAssertEqual(try PortableProjectSync.readOpenCatalogue(home: directory.resolvingSymlinksInPath().path), projects)
        XCTAssertEqual(sqlite3_exec(database, "ROLLBACK;", nil, nil, nil), SQLITE_OK)
    }
}
