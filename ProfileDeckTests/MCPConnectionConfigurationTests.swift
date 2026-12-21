import XCTest
@testable import ProfileDeck

final class MCPConnectionConfigurationTests: XCTestCase {
    private let connection = MCPConnectionConfiguration(
        executablePath: "/Applications/Profile Deck.app/Contents/Resources/ProfileDeckThreadBridge",
        profileHome: "/Users/example/Profile \"A\"/home",
        registryPath: "/Users/example/Library/Application Support/Profile Deck/deck.sqlite"
    )

    func testDefaultConnectionPrefersCanonicalSourceRegardlessOfOrder() {
        let primary = Profile(name: "Primary", homePath: "/fixture/primary", dataPath: "/fixture/data-primary")
        let secondary = Profile(name: "Secondary", homePath: "/fixture/secondary", dataPath: "/fixture/data-secondary")
        XCTAssertEqual(MCPConnectionConfiguration.defaultProfile(in: [secondary, primary], sourceHome: primary.homePath)?.id, primary.id)
        XCTAssertEqual(MCPConnectionConfiguration.defaultProfile(in: [primary, secondary], sourceHome: primary.homePath)?.id, primary.id)
    }

    func testDefaultConnectionExcludesDisabledAndUsesStableFallback() {
        var primary = Profile(name: "Primary", homePath: "/fixture/primary", dataPath: "/fixture/data-primary")
        primary.localThreadLinksEnabled = false
        var first = Profile(name: "First", homePath: "/fixture/first", dataPath: "/fixture/data-first")
        var recent = Profile(name: "Recent", homePath: "/fixture/recent", dataPath: "/fixture/data-recent")
        first.createdAt = Date(timeIntervalSince1970: 10)
        recent.createdAt = Date(timeIntervalSince1970: 20)
        XCTAssertEqual(MCPConnectionConfiguration.defaultProfile(in: [primary, recent, first], sourceHome: primary.homePath)?.id, first.id)
        XCTAssertEqual(MCPConnectionConfiguration.defaultProfile(in: [first, recent, primary], sourceHome: primary.homePath)?.id, first.id)
        XCTAssertNil(MCPConnectionConfiguration.defaultProfile(in: [primary], sourceHome: primary.homePath))
    }

    func testJSONMatchesStandardStdioConfiguration() throws {
        let json = try XCTUnwrap(connection.text(format: .json))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let servers = try XCTUnwrap(document["mcpServers"] as? [String: [String: Any]])
        let server = try XCTUnwrap(servers[MCPConnectionConfiguration.serverName])
        XCTAssertEqual(server["command"] as? String, connection.executablePath)
        XCTAssertEqual(server["args"] as? [String], [])
        XCTAssertEqual(server["env"] as? [String: String], connection.environment)
        XCTAssertEqual(Set(server.keys), ["command", "args", "env"])
    }

    func testCodexTOMLUsesActualPathsAndEscapedValues() throws {
        let toml = try XCTUnwrap(connection.text(format: .toml))
        XCTAssertTrue(toml.contains("[mcp_servers.profile_deck_threads]"))
        XCTAssertTrue(toml.contains("command = \"\(connection.executablePath)\""))
        XCTAssertTrue(toml.contains("[mcp_servers.profile_deck_threads.env]"))
        XCTAssertTrue(toml.contains(#"CODEX_HOME = "/Users/example/Profile \"A\"/home""#))
        XCTAssertTrue(toml.contains("PROFILE_DECK_DATABASE = \"\(connection.registryPath)\""))
        XCTAssertFalse(toml.contains(#"\/"#))
    }
}
