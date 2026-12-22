import Foundation

enum JSONValue: Codable, Sendable, Equatable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }
    var object: [String: JSONValue]? { if case .object(let v) = self { v } else { nil } }
    var array: [JSONValue]? { if case .array(let v) = self { v } else { nil } }
    var string: String? { if case .string(let v) = self { v } else { nil } }
    var int: Int? { if case .number(let v) = self, v.isFinite, v >= Double(Int.min), v < Double(Int.max) { Int(v) } else { nil } }
    var bool: Bool? { if case .bool(let v) = self { v } else { nil } }
    subscript(_ key: String) -> JSONValue { object?[key] ?? .null }
}

enum ProviderRPCError: Error, LocalizedError, Sendable {
    case unavailable, busy, rejected(Int?), malformed, timeout
    var errorDescription: String? {
        switch self {
        case .unavailable: "The provider helper is unavailable. Use the provider's Settings."
        case .busy: "Close this profile before changing its configuration."
        case .rejected(let code): "The provider rejected the request\(code.map { " (code \($0))" } ?? ""). No unverified result was applied."
        case .malformed: "The provider returned an unsupported response."
        case .timeout: "The provider helper timed out."
        }
    }
}

/// A short-lived account reader or closed-profile administration session. Neither observes desktop tasks.
actor ProviderRPC {
    enum Purpose: Sendable { case configuration, accountUsage, mcpOAuth, capabilityInventory, projectRead, projectConfiguration }
    private let profile: Profile
    private let purpose: Purpose
    private var transport: ProviderTransport?
    private var operationLock: ProfileOperationLock?
    private var busy = false
    private var sequence = 1

    init(profile: Profile, purpose: Purpose = .configuration) { self.profile = profile; self.purpose = purpose }

    nonisolated static func permits(method: String, params: JSONValue, purpose: Purpose) -> Bool {
        let allowed: [String]
        switch purpose {
        case .accountUsage: allowed = ["account/read", "account/rateLimits/read"]
        case .configuration: allowed = ["config/read", "configRequirements/read", "config/batchWrite", "config/value/write", "account/read"]
        case .capabilityInventory: allowed = ["plugin/list"]
        case .mcpOAuth: allowed = ["config/read", "mcpServerStatus/list", "mcpServer/oauth/login"]
        case .projectRead: allowed = ["project/list"]
        case .projectConfiguration: allowed = ["project/list", "project/read", "project/create", "project/update", "project/move"]
        }
        guard allowed.contains(method) else { return false }
        if purpose == .projectRead || purpose == .projectConfiguration {
            return PortableProjectCatalogue.validRequest(method: method, params: params)
        }
        if purpose == .capabilityInventory { return params == .object(["forceRefetch": .bool(false)]) }
        if purpose == .accountUsage {
            return method == "account/read"
                ? params == .object(["refreshToken": .bool(false)])
                : params == .object([:])
        }
        if purpose == .mcpOAuth {
            switch method {
            case "config/read": return params == .object(["includeLayers": .bool(true)])
            case "mcpServerStatus/list":
                return params["detail"].string == "toolsAndAuthOnly" && params.object?.keys.allSatisfy { ["detail", "cursor", "limit"].contains($0) } == true
            default:
                return params["name"].string?.isEmpty == false && params.object?.keys.allSatisfy { ["name", "timeoutSecs"].contains($0) } == true
            }
        }
        return method != "account/read" || params["refreshToken"].bool == false
    }

    func call(method: String, params: JSONValue = .object([:])) async throws -> JSONValue {
        guard Self.permits(method: method, params: params, purpose: purpose) else { throw ProviderRPCError.unavailable }
        guard !busy else { throw ProviderRPCError.busy }
        if method == "account/read", params["refreshToken"].bool != false { throw ProviderRPCError.unavailable }
        busy = true
        defer { busy = false }
        do {
            if transport == nil {
                if purpose == .configuration || purpose == .projectRead || purpose == .projectConfiguration {
                    let snapshot = await NativeAdapter().inspect(profile: profile)
                    guard snapshot.state == .closed else { throw ProviderRPCError.busy }
                    let lock = try ProfileOperationLock(home: profile.canonicalHome)
                    operationLock = lock
                    let checked = await NativeAdapter().inspect(profile: profile)
                    guard checked.state == .closed else { throw ProviderRPCError.busy }
                }
                try await NativeAdapter.validateClient(profile: profile)
                let p = profile
                let created = try await Task.detached(priority: .utility) { try ProviderTransport(profile: p) }.value
                transport = created
                let projectPurpose = purpose == .projectRead || purpose == .projectConfiguration
                var capabilities: [String: JSONValue] = ["experimentalApi": .bool(purpose == .configuration || projectPurpose)]
                if projectPurpose { capabilities["explicitGatewayOauth"] = .bool(true) }
                let initialized = try await exchange(created, method: "initialize", params: .object([
                    "clientInfo": .object(["name": .string("profile_deck"), "version": .string("0.1.5")]),
                    "capabilities": .object(capabilities)
                ]))
                if projectPurpose {
                    guard let home = initialized["codexHome"].string, home.hasPrefix("/"),
                          NativeAdapter.canonical(home) == profile.canonicalHome else { throw ProviderRPCError.malformed }
                }
                try await Task.detached(priority: .utility) {
                    try created.write(.object(["method": .string("initialized")]))
                }.value
            }
            guard let transport else { throw ProviderRPCError.unavailable }
            if purpose == .projectConfiguration, method != "project/list", method != "project/read" {
                guard await NativeAdapter().inspect(profile: profile).state == .closed else { throw ProviderRPCError.busy }
            }
            if method == "mcpServer/oauth/login", let name = params["name"].string {
                transport.clearMCPCompletions(name: name)
            }
            return try await exchange(transport, method: method, params: params)
        } catch {
            await shutdown()
            throw error
        }
    }

    private func exchange(_ transport: ProviderTransport, method: String, params: JSONValue) async throws -> JSONValue {
        sequence += 1
        let id = sequence
        let request = Task.detached(priority: .utility) {
            try transport.request(id: id, method: method, params: params)
        }
        return try await withTaskCancellationHandler {
            try await request.value
        } onCancel: {
            request.cancel()
        }
    }

    func close() async {
        // The caller must await its operation before closing; do not race a stream reader.
        guard !busy else { return }
        await shutdown()
    }

    func abort() async {
        if let transport { await Task.detached(priority: .utility) { transport.stop() }.value }
        transport = nil
        operationLock = nil
    }

    func waitForMCPCompletion(name: String, timeout: TimeInterval = 180) async throws -> JSONValue {
        guard purpose == .mcpOAuth, !busy, let transport else { throw ProviderRPCError.unavailable }
        busy = true
        defer { busy = false }
        do {
            return try await Task.detached(priority: .utility) {
                try transport.waitForMCPCompletion(name: name, timeout: timeout)
            }.value
        } catch {
            await shutdown()
            throw error
        }
    }

    private func shutdown() async {
        if let transport { await Task.detached(priority: .utility) { transport.stop() }.value }
        transport = nil
        operationLock = nil
    }
}
