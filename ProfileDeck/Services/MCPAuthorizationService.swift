import Foundation
import Darwin

struct MCPServerAuthorization: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let authStatus: String
    let toolCount: Int
    let pluginID: String?
    var discoveryFailed = false

    var canStartOAuth: Bool { !["unsupported", "bearerToken"].contains(authStatus) }
    var summary: String {
        switch authStatus {
        case "oAuth": toolCount == 0 ? "OAuth token present · no tools reported" : "OAuth token present · \(toolCount) tools reported"
        case "notLoggedIn": "Sign-in required"
        case "bearerToken": "Uses a configured bearer token"
        case "unsupported": "OAuth unavailable for this server"
        default: "Authorization has not been verified"
        }
    }
}

enum MCPAuthorizationError: LocalizedError, Equatable {
    case unsupportedResponse
    case browserAccountMismatch
    case timedOut
    case cancelled
    case providerRejected
    case statusNotConfirmed
    case profileMustClose
    case storageNotVerified

    var errorDescription: String? {
        switch self {
        case .unsupportedResponse: "Codex did not return a valid MCP authorization link. Check this server in its native settings."
        case .browserAccountMismatch: "This authorization link belongs to a different ChatGPT account. Open the selected profile's Chrome session and sign into the account shown in Profile Deck, then start a fresh login."
        case .timedOut: "MCP sign-in timed out. Start a fresh login in the selected account's Chrome session."
        case .cancelled: "MCP sign-in was cancelled. No credential was copied between accounts."
        case .providerRejected: "Codex could not finish this MCP sign-in. Check that the selected Chrome session uses the same ChatGPT account, then retry."
        case .statusNotConfirmed: "Codex finished the browser flow, but MCP authorization was not confirmed. Start a new task in this account and check its MCP tools."
        case .profileMustClose: "Close this Codex account before preparing separate MCP credentials. Its tasks and other accounts will not be closed by Profile Deck."
        case .storageNotVerified: "Codex could not verify separate MCP credential storage for this account. Its existing credentials were preserved."
        }
    }

    static func classify(_ providerMessage: String?) -> MCPAuthorizationError {
        let message = providerMessage?.lowercased() ?? ""
        if message.contains("not owned") || message.contains("wrong account") { return .browserAccountMismatch }
        if message.contains("timed out") || message.contains("timeout") { return .timedOut }
        if message.contains("cancel") { return .cancelled }
        return .providerRejected
    }
}

/// One short-lived app-server per selected profile. It uses the same isolated
/// CODEX_HOME as that profile and never calls plugin installation or token APIs.
actor MCPAuthorizationService {
    private static let storeKey = "mcp_oauth_credentials_store"
    private let rpc: ProviderRPC
    private let profile: Profile

    init(profile: Profile) {
        self.profile = profile
        rpc = ProviderRPC(profile: profile, purpose: .mcpOAuth)
    }

    func configurationResponse() async throws -> JSONValue {
        try await rpc.call(method: "config/read", params: .object(["includeLayers": .bool(true)]))
    }

    func configurationValues() async throws -> [String: JSONValue] {
        Self.userLayer(try await configurationResponse(), profile: profile)?["config"].object ?? [:]
    }

    /// Change the default store only when every eligible configured endpoint has
    /// known authorization state and no detected MCP OAuth session needs it.
    /// Hosted plugins alone do not justify changing a profile's local store.
    static func automaticStorageVersion(_ response: JSONValue, profile: Profile,
                                        servers: [MCPServerAuthorization]) -> String? {
        guard let version = unconfiguredStoreVersion(response, profile: profile),
              servers.allSatisfy({ ["notLoggedIn", "bearerToken", "unsupported"].contains($0.authStatus) }) else { return nil }
        // A disabled or unavailable HTTP server can still have a saved login.
        let httpServers = (response["config"]["mcp_servers"].object ?? [:]).filter { $0.value["url"].string != nil }
        guard !httpServers.isEmpty, httpServers.allSatisfy({ name, config in
            let direct = servers.filter { $0.name == name && $0.pluginID == nil }
            guard config["enabled"].bool != false, direct.count == 1, let status = direct.first else { return false }
            // An OAuth challenge can prevent tool discovery and still give a
            // definitive signed-out status. Unsupported with a failure is ambiguous.
            return !status.discoveryFailed || status.authStatus == "notLoggedIn"
        }), httpServers.contains(where: { name, config in
            guard config["auth"].string != "chatgpt",
                  let url = config["url"].string.flatMap(URLComponents.init(string:)),
                  url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
                  url.user == nil, url.password == nil else { return false }
            return servers.contains { $0.name == name && $0.pluginID == nil && $0.authStatus == "notLoggedIn" }
        }) else { return nil }
        return version
    }

    private static func unconfiguredStoreVersion(_ response: JSONValue, profile: Profile) -> String? {
        let selectedMode = response["config"][storeKey]
        guard response["config"].object != nil, selectedMode == .null || selectedMode == .string("auto"),
              let layers = response["layers"].array,
              layers.allSatisfy({ $0["config"].object != nil && $0["config"][storeKey] == .null }),
              let version = userLayer(response, profile: profile)?["version"].string, !version.isEmpty else { return nil }
        return version
    }

    static func prepareIsolatedStorage(profile: Profile, expectedVersion: String) async throws {
        let rpc = ProviderRPC(profile: profile, purpose: .configuration)
        do {
            let response = try await rpc.call(method: "config/read", params: .object(["includeLayers": .bool(true)]))
            guard unconfiguredStoreVersion(response, profile: profile) == expectedVersion else {
                throw MCPAuthorizationError.storageNotVerified
            }
            guard await NativeAdapter().inspect(profile: profile).state == .closed else {
                throw MCPAuthorizationError.profileMustClose
            }
            try Task.checkCancellation()
            _ = try await rpc.call(method: "config/batchWrite", params: .object([
                "expectedVersion": .string(expectedVersion),
                "filePath": .string(URL(fileURLWithPath: profile.canonicalHome).appendingPathComponent("config.toml").path),
                "reloadUserConfig": .bool(false),
                "edits": .array([.object([
                    "keyPath": .string(storeKey),
                    "value": .string("file"),
                    "mergeStrategy": .string("replace")
                ])])
            ]))
            let checked = try await rpc.call(method: "config/read", params: .object(["includeLayers": .bool(true)]))
            guard userLayer(checked, profile: profile)?["config"][storeKey].string == "file",
                  checked["config"][storeKey].string == "file" else {
                throw MCPAuthorizationError.storageNotVerified
            }
            await rpc.close()
        } catch {
            await rpc.close()
            throw error
        }
    }

    static func userLayer(_ response: JSONValue, profile: Profile) -> JSONValue? {
        let path = URL(fileURLWithPath: profile.canonicalHome).appendingPathComponent("config.toml").standardizedFileURL.path
        return response["layers"].array?.first {
            $0["name"]["type"].string == "user" && $0["name"]["file"].string == path
        }
    }

    func listServers() async throws -> [MCPServerAuthorization] {
        var result: [MCPServerAuthorization] = []
        var cursor: String?
        for _ in 0..<5 {
            var params: [String: JSONValue] = ["detail": .string("toolsAndAuthOnly"), "limit": .number(100)]
            if let cursor { params["cursor"] = .string(cursor) }
            let response = try await rpc.call(method: "mcpServerStatus/list", params: .object(params))
            guard let entries = response["data"].array else { throw MCPAuthorizationError.unsupportedResponse }
            let decoded = entries.compactMap(Self.decodeServer)
            guard decoded.count == entries.count else { throw MCPAuthorizationError.unsupportedResponse }
            result += decoded
            cursor = response["nextCursor"].string
            if cursor == nil { break }
        }
        guard cursor == nil else { throw MCPAuthorizationError.unsupportedResponse }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func beginLogin(serverName: String) async throws -> URL {
        let response = try await rpc.call(method: "mcpServer/oauth/login", params: .object([
            "name": .string(serverName), "timeoutSecs": .number(180)
        ]))
        guard let link = response["authorizationUrl"].string else { throw MCPAuthorizationError.unsupportedResponse }
        return try MCPBrowserService.authorizationURL(from: link)
    }

    func finishLogin(serverName: String) async throws -> MCPServerAuthorization {
        let completion = try await rpc.waitForMCPCompletion(name: serverName, timeout: 185)
        guard completion["success"].bool == true else {
            throw MCPAuthorizationError.classify(completion["error"].string)
        }
        for attempt in 0..<6 {
            if let status = try await listServers().first(where: { $0.name == serverName }),
               status.authStatus == "oAuth" {
                guard Self.credentialFileIsPrivate(home: profile.canonicalHome) else {
                    throw MCPAuthorizationError.storageNotVerified
                }
                return status
            }
            if attempt < 5 { try await Task.sleep(for: .milliseconds(500)) }
        }
        throw MCPAuthorizationError.statusNotConfirmed
    }

    func close() async { await rpc.close() }
    func cancel() async { await rpc.abort() }

    static func decodeServer(_ item: JSONValue) -> MCPServerAuthorization? {
        guard let name = item["name"].string, !name.isEmpty,
              let authStatus = item["authStatus"].string else { return nil }
        return MCPServerAuthorization(name: name, authStatus: authStatus,
                                      toolCount: item["tools"].object?.count ?? item["tools"].array?.count ?? 0,
                                      pluginID: item["pluginId"].string,
                                      discoveryFailed: item["toolsError"].string != nil)
    }

    static func credentialFileIsPrivate(home: String) -> Bool {
        let path = URL(fileURLWithPath: home).appendingPathComponent(".credentials.json").path
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: path)) != nil { return false }
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = attributes[.posixPermissions] as? NSNumber else { return false }
        return permissions.intValue & 0o077 == 0
    }
}
