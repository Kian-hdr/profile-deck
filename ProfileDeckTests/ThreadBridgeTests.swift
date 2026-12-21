import XCTest
import SQLite3

final class ThreadBridgeTests: XCTestCase {
    func testDestinationMCPReadsForeignLocalThreadTextOnly() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent("profile-deck-thread-bridge-\(UUID().uuidString)")
        defer { try? files.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination")
        let source = root.appendingPathComponent("source")
        let app = root.appendingPathComponent("FakeCodex.app")
        for path in [destination, source, app.appendingPathComponent("Contents/MacOS"), app.appendingPathComponent("Contents/Resources/codex-cli/bin")] {
            try files.createDirectory(at: path, withIntermediateDirectories: true)
        }
        try Data().write(to: source.appendingPathComponent("source-marker"))
        let info: [String: Any] = ["CFBundleIdentifier": "com.openai.codex", "CFBundleExecutable": "FakeCodex", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let fake = app.appendingPathComponent("Contents/Resources/codex-cli/bin/codex")
        let id = "123e4567-e89b-12d3-a456-426614174000"
        let duplicateID = "123e4567-e89b-12d3-a456-426614174001"
        let unavailableID = "123e4567-e89b-12d3-a456-426614174002"
        let destinationID = UUID().uuidString.lowercased()
        let sourceID = UUID().uuidString.lowercased()
        let disabledID = UUID().uuidString.lowercased()
        for (home, ids) in [(destination, [duplicateID]), (source, [duplicateID, id])] {
            var index: OpaquePointer?
            XCTAssertEqual(sqlite3_open(home.appendingPathComponent("state_5.sqlite").path, &index), SQLITE_OK)
            defer { sqlite3_close(index) }
            XCTAssertEqual(sqlite3_exec(index, "CREATE TABLE threads (id TEXT PRIMARY KEY)", nil, nil, nil), SQLITE_OK)
            for threadID in ids {
                XCTAssertEqual(sqlite3_exec(index, "INSERT INTO threads VALUES ('\(threadID)')", nil, nil, nil), SQLITE_OK)
            }
        }
        let script = """
        #!/bin/sh
        while IFS= read -r message; do
          case "$message" in
            *thread*list*)
              if [ -f "$CODEX_HOME/source-marker" ]; then
                printf '%s\\n' '{"id":2,"result":{"data":[{"id":"\(id)","name":"Fixture title","updatedAt":1234,"preview":"private first prompt","cwd":"/private/path"}],"nextCursor":"fixture-cursor"}}'
              else
                printf '%s\\n' '{"id":2,"result":{"data":[]}}'
              fi ;;
            *thread*read*)
              case "$message" in
                *\(unavailableID)*)
                  printf '%s\\n' '{"id":2,"error":{"code":-32603,"message":"private diagnostic"}}'
                  continue ;;
              esac
              if [ -f "$CODEX_HOME/source-marker" ]; then
                printf '%s\\n' '{"id":2,"result":{"thread":{"id":"\(id)","turns":[{"items":[{"type":"userMessage","content":[{"type":"text","text":"Foreign user phrase"}]},{"type":"agentMessage","text":"Foreign assistant phrase","phase":"final_answer"},{"type":"reasoning","content":"hidden reasoning"},{"type":"commandExecution","aggregatedOutput":"secret tool output"}]}]}}}'
              else
                touch "$CODEX_HOME/fallback-was-used"
                printf '%s\\n' '{"id":2,"error":{"code":-32602,"message":"thread not found"}}'
              fi ;;
          esac
        done
        """
        try script.write(to: fake, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)

        let database = root.appendingPathComponent("deck.sqlite")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE deck_state (id INTEGER PRIMARY KEY, schema_version INTEGER, payload BLOB)", nil, nil, nil), SQLITE_OK)
        let payload = try JSONSerialization.data(withJSONObject: ["profiles": [
            ["id": destinationID, "name": "Destination", "homePath": destination.path, "appPath": app.path,
             "color": "blue", "manualOrder": 0, "observedAccount": "private account identifier"],
            ["id": sourceID, "name": "Source", "homePath": source.path, "appPath": app.path,
             "color": "green", "manualOrder": 1, "billingSourceID": "private credential identifier"],
            ["id": disabledID, "name": "Disabled", "homePath": root.appendingPathComponent("disabled").path,
             "appPath": app.path, "localThreadLinksEnabled": false]
        ], "settings": ["appearance": "Dark", "showFloatingTabs": true, "privateSetting": "private setting value"]])
        let hex = payload.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(sqlite3_exec(db, "INSERT INTO deck_state VALUES (1, 1, X'\(hex)')", nil, nil, nil), SQLITE_OK)

        let bridge = try XCTUnwrap(Bundle.main.resourceURL?.appendingPathComponent("ProfileDeckThreadBridge"))
        XCTAssertTrue(files.isExecutableFile(atPath: bridge.path))
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = bridge
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["PROFILE_DECK_DATABASE"] = database.path
        environment["CODEX_HOME"] = destination.path
        process.environment = environment
        try process.run()
        let editRequestID = UUID().uuidString
        let createRequestID = UUID().uuidString
        func rpc(_ id: Int, _ name: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id, "method": "tools/call", "params": ["name": name, "arguments": arguments]]
        }
        let calls: [[String: Any]] = [
            ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]],
            ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
        ] + [
            (3, "[Source](<codex://threads/\(id.uppercased())>)"),
            (4, "https://chatgpt.com/c/private"),
            (5, "codex://threads/\(duplicateID)"),
            (6, "`codex://threads/\(unavailableID)`")
        ].map { (callID, url) in
            ["jsonrpc": "2.0", "id": callID, "method": "tools/call",
             "params": ["name": "read_local_thread", "arguments": ["url": url]]]
        } + [
            ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": ["name": "list_profile_deck_instances"]],
            ["jsonrpc": "2.0", "id": 8, "method": "tools/call", "params": [
                "name": "list_profile_deck_threads", "arguments": ["profile_id": sourceID]
            ]],
            ["jsonrpc": "2.0", "id": 9, "method": "tools/call", "params": [
                "name": "list_profile_deck_threads", "arguments": ["profile_id": disabledID]
            ]],
            ["jsonrpc": "2.0", "id": 10, "method": "tools/call", "params": ["name": "list_profile_deck_versions", "arguments": [:]]],
            ["jsonrpc": "2.0", "id": 11, "method": "tools/call", "params": ["name": "profile_deck_version_request_status", "arguments": ["request_id": UUID().uuidString]]],
            rpc(12, "list_profile_deck_profiles"),
            rpc(13, "get_profile_deck_settings"),
            rpc(14, "get_profile_deck_profile_usage", ["profile_id": sourceID]),
            rpc(15, "edit_profile_deck_profile", ["request_id": editRequestID, "profile_id": sourceID, "name": "Updated", "color": "purple"]),
            rpc(16, "edit_profile_deck_profile", ["request_id": editRequestID, "profile_id": sourceID, "name": "Updated", "color": "purple"]),
            rpc(17, "edit_profile_deck_profile", ["request_id": editRequestID, "profile_id": sourceID, "name": "Conflict"]),
            rpc(18, "edit_profile_deck_profile", ["request_id": UUID().uuidString, "profile_id": sourceID, "admin_key": "fixture-forbidden-field"]),
            rpc(19, "get_profile_deck_profile_status", ["profile_id": disabledID]),
            rpc(20, "remove_profile_deck_registration", ["request_id": UUID().uuidString, "profile_id": sourceID, "confirmed": false]),
            rpc(21, "create_profile_deck_versioned_instance", ["request_id": createRequestID, "name": "Latest fixture"]),
            rpc(22, "profile_deck_version_request_status", ["request_id": editRequestID])
        ]

        for call in calls {
            var data = try JSONSerialization.data(withJSONObject: call)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        try input.fileHandleForWriting.close()
        let responses = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let objects = try responses.split(separator: 10).map { try JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
        let result = try XCTUnwrap(objects.compactMap { $0 }.first { $0["id"] as? Int == 3 }?["result"] as? [String: Any])
        XCTAssertNil(result["isError"])
        let text = try XCTUnwrap((result["content"] as? [[String: Any]])?.first?["text"] as? String)
        XCTAssertTrue(text.contains("Source profile: Source"))
        XCTAssertTrue(text.contains("Foreign user phrase"))
        XCTAssertTrue(text.contains("Foreign assistant phrase"))
        XCTAssertFalse(text.contains("hidden reasoning"))
        XCTAssertFalse(text.contains("secret tool output"))
        XCTAssertFalse(files.fileExists(atPath: destination.appendingPathComponent("fallback-was-used").path))
        func response(_ callID: Int) throws -> [String: Any] {
            try XCTUnwrap(objects.compactMap { $0 }.first { $0["id"] as? Int == callID }?["result"] as? [String: Any])
        }
        let instances = try XCTUnwrap((response(7)["structuredContent"] as? [String: Any])?["instances"] as? [[String: Any]])
        XCTAssertEqual(instances.compactMap { $0["name"] as? String }, ["Destination", "Source"])
        XCTAssertEqual(instances.first?["isCurrentProfile"] as? Bool, true)
        let listing = try XCTUnwrap(response(8)["structuredContent"] as? [String: Any])
        let first = try XCTUnwrap((listing["threads"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["url"] as? String, "codex://threads/" + id)
        XCTAssertEqual(first["title"] as? String, "Fixture title")
        XCTAssertNil(first["preview"])
        XCTAssertNil(first["cwd"])
        XCTAssertEqual(listing["nextCursor"] as? String, "fixture-cursor")
        XCTAssertEqual(try response(9)["isError"] as? Bool, true)
        let tools = try XCTUnwrap(response(2)["tools"] as? [[String: Any]])
        let names = tools.compactMap { $0["name"] as? String }
        XCTAssertTrue(names.contains("create_profile_deck_versioned_instance"))
        XCTAssertTrue(names.contains("test_profile_deck_version_execution"))
        let managementTools = ["list_profile_deck_profiles", "get_profile_deck_profile_status", "get_profile_deck_profile_usage",
                               "edit_profile_deck_profile", "reorder_profile_deck_profile", "reorder_profile_deck_version",
                               "activate_profile_deck_instance", "remove_profile_deck_registration", "refresh_profile_deck",
                               "get_profile_deck_settings", "update_profile_deck_settings", "refresh_profile_deck_billing",
                               "disconnect_profile_deck_billing", "restart_profile_deck_instance", "open_profile_deck_editor",
                               "reset_profile_deck_floating_tabs", "set_profile_deck_launch_at_login", "set_profile_deck_native_menu_bar_icons",
                               "get_profile_deck_billing_status", "show_profile_deck_manager", "show_profile_deck_switcher"]
        XCTAssertTrue(managementTools.allSatisfy(names.contains))
        XCTAssertEqual(Set(names).count, names.count)
        let listedProfiles = try XCTUnwrap((response(12)["structuredContent"] as? [String: Any])?["profiles"] as? [[String: Any]])
        XCTAssertEqual(listedProfiles.compactMap { $0["name"] as? String }, ["Destination", "Source"])
        for record in listedProfiles {
            XCTAssertNil(record["homePath"])
            XCTAssertNil(record["observedAccount"])
            XCTAssertNil(record["billingSourceID"])
        }
        let settings = try XCTUnwrap((response(13)["structuredContent"] as? [String: Any])?["settings"] as? [String: Any])
        XCTAssertEqual(settings["appearance"] as? String, "Dark")
        XCTAssertNil(settings["privateSetting"])
        let usage = try XCTUnwrap((response(14)["structuredContent"] as? [String: Any])?["usage"] as? [String: Any])
        XCTAssertEqual(usage["availability"] as? String, "not_observed")
        for callID in [15, 16, 22] {
            let receipt = try XCTUnwrap(response(callID)["structuredContent"] as? [String: Any])
            XCTAssertEqual(receipt["state"] as? String, "pending")
            let request = try XCTUnwrap(receipt["request"] as? [String: Any])
            XCTAssertEqual((request["parameters"] as? [String: String])?["name"], "Updated")
            XCTAssertEqual((request["parameters"] as? [String: String])?["color"], "purple")
        }
        for callID in [17, 18, 19, 20] { XCTAssertEqual(try response(callID)["isError"] as? Bool, true) }
        let create = try XCTUnwrap(response(21)["structuredContent"] as? [String: Any])
        XCTAssertEqual(create["state"] as? String, "pending")
        XCTAssertEqual((create["request"] as? [String: Any])?["versionID"] as? String, "latest")

        let listedVersions = try XCTUnwrap((response(10)["structuredContent"] as? [String: Any])?["versions"] as? [[String: Any]])
        XCTAssertTrue(listedVersions.isEmpty)
        XCTAssertEqual(try response(11)["isError"] as? Bool, true)
        for (callID, message) in [(4, "Use a codex://threads"), (5, "More than one registered profile"), (6, "reader is unavailable")] {
            let failure = try XCTUnwrap(objects.compactMap { $0 }.first { $0["id"] as? Int == callID }?["result"] as? [String: Any])
            XCTAssertEqual(failure["isError"] as? Bool, true)
            let detail = try XCTUnwrap((failure["content"] as? [[String: Any]])?.first?["text"] as? String)
            XCTAssertTrue(detail.contains(message), detail)
            XCTAssertFalse(detail.contains("private diagnostic"))
        }

        let unbound = Process(), unboundInput = Pipe(), unboundOutput = Pipe()
        unbound.executableURL = bridge
        environment.removeValue(forKey: "CODEX_HOME")
        unbound.environment = environment
        unbound.standardInput = unboundInput
        unbound.standardOutput = unboundOutput
        unbound.standardError = FileHandle.nullDevice
        try unbound.run()
        var call = try JSONSerialization.data(withJSONObject: calls[6])
        call.append(10)
        try unboundInput.fileHandleForWriting.write(contentsOf: call)
        try unboundInput.fileHandleForWriting.close()
        let rejected = unboundOutput.fileHandleForReading.readDataToEndOfFile()
        unbound.waitUntilExit()
        let unboundReply = try XCTUnwrap(try JSONSerialization.jsonObject(with: rejected) as? [String: Any])
        XCTAssertEqual((unboundReply["result"] as? [String: Any])?["isError"] as? Bool, true)
    }
}
