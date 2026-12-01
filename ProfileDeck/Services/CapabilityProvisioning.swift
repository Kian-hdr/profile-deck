import Foundation

actor CapabilityProvisioning {
    struct Item: Codable, Equatable, Sendable {
        let kind: String
        let name: String
        var installation: String
        var discovery = "unverified"
        var authorization = "unverified"
        var pluginID: String? = nil
    }

    struct Report: Codable, Sendable {
        let profileID: UUID
        let checkedAt: Date
        let items: [Item]
    }

    private let sharing: SharingService
    private let integrations: IntegrationService
    private let runtime: SharingService.RuntimeCheck
    private let statusURL: URL
    private var reports: [UUID: Report] = [:]

    init(directory: URL, sharing: SharingService = SharingService(),
         integrations: IntegrationService = IntegrationService(),
         runtime: @escaping SharingService.RuntimeCheck = { await NativeAdapter().snapshot(profile: $0) }) {
        self.sharing = sharing
        self.integrations = integrations
        self.runtime = runtime
        statusURL = directory.appendingPathComponent("capability-status.json")
    }

    func reconcile(_ profile: Profile, world: SharedWorld, profiles: [Profile]) async -> Bool {
        guard !Task.isCancelled else { return false }
        guard profile.automaticallySharesResources else {
            return publish(profile, [.init(kind: "profile", name: "Shared resources", installation: "automatic setup disabled")])
        }
        let canonicalHome = NativeAdapter.canonical(world.sourceHome)
        guard let source = profiles.first(where: { $0.canonicalHome == canonicalHome }),
              world.memoryOwnerID == nil || world.memoryOwnerID == source.id else {
            return publish(profile, [.init(kind: "source", name: "Shared profile", installation: "verified source unavailable")])
        }
        let closed = await runtime(profile).state == .closed
        guard closed else {
            var items = [Item(kind: "profile", name: "Capability setup", installation: "waiting for client to close")]
            items += await discover(profile)
            guard !Task.isCancelled else { return false }
            _ = publish(profile, items)
            return false
        }

        var items: [Item] = []
        do {
            let state = try await sharing.reconcileSkillLink(profile: profile, world: world)
            items.append(.init(kind: "skills", name: "Shared skills", installation: state.rawValue))
        } catch {
            items.append(.init(kind: "skills", name: "Shared skills", installation: "retry pending"))
        }
        guard !Task.isCancelled else { return false }

        if profile.id != source.id {
            do {
                let result = try await sharing.apply(profile: profile, world: world, allProfiles: profiles, capabilitiesOnly: true)
                if result.state != .applied && result.state != .conflict {
                    items.append(.init(kind: "mcp", name: "Shared configuration", installation: "retry pending"))
                }
            } catch {
                items.append(.init(kind: "mcp", name: "Shared configuration", installation: "retry pending"))
            }
            guard !Task.isCancelled else { return false }
            do {
                let sourcePlugins = try await integrations.installedPlugins(for: source)
                let targetConfig = try await sharing.readConfiguration(profile)
                let explicitDisables = targetConfig.values["plugins"]?.object ?? [:]
                let wanted = sourcePlugins.filter { explicitDisables[$0.source]?.object?["enabled"]?.bool != false }
                items += try await integrations.reconcilePlugins(wanted, for: profile)
            } catch {
                items.append(.init(kind: "plugin", name: "Plugin inventory", installation: "retry pending"))
            }
        }

        guard !Task.isCancelled, await runtime(profile).state == .closed else { return false }
        items += await discover(profile, prepareLocalOAuth: true)
        guard !Task.isCancelled else { return false }
        return publish(profile, items) && !items.contains {
            $0.installation.hasPrefix("waiting") || $0.installation == "retry pending"
                || $0.installation == "unverified" || $0.discovery == "provider discovery failed"
        }
    }

    private func discover(_ profile: Profile, prepareLocalOAuth: Bool = false) async -> [Item] {
        let authorization = MCPAuthorizationService(profile: profile)
        let response = try? await authorization.configurationResponse()
        let servers = try? await authorization.listServers()
        await authorization.close()
        let config = response?["config"].object
        let configured = config?["mcp_servers"]?.object ?? [:]
        let usesProfileStore = config?["mcp_oauth_credentials_store"]?.string == "file"
        let isolatedOAuth = usesProfileStore
            && MCPAuthorizationService.credentialFileIsPrivate(home: profile.canonicalHome)
        var items = Self.describeServers(configured: configured, servers: servers, isolatedOAuth: isolatedOAuth)
        if servers == nil {
            items.append(.init(kind: "mcp", name: "Provider discovery", installation: "retry pending"))
        }
        if usesProfileStore {
            items.append(.init(kind: "mcp", name: "Local OAuth storage", installation: "profile credential store configured"))
        } else if prepareLocalOAuth, !Task.isCancelled, let response, let servers,
                  let version = MCPAuthorizationService.automaticStorageVersion(response, profile: profile, servers: servers) {
            do {
                try await MCPAuthorizationService.prepareIsolatedStorage(profile: profile, expectedVersion: version)
                items.append(.init(kind: "mcp", name: "Local OAuth storage", installation: "profile credential store configured"))
            } catch {
                items.append(.init(kind: "mcp", name: "Local OAuth storage", installation: "retry pending"))
            }
        }
        items.append(.init(kind: "connector", name: "Hosted account connectors", installation: "provider-managed",
                           authorization: "provider exposes no headless authorization route"))
        return items
    }

    static func describeServers(configured: [String: JSONValue], servers: [MCPServerAuthorization]?,
                                isolatedOAuth: Bool) -> [Item] {
        func describe(_ name: String, configuration: JSONValue?, server: MCPServerAuthorization?) -> Item {
            let pluginID = server?.pluginID
            let kind = pluginID == nil ? "mcp" : "connector"
            if configuration?["enabled"].bool == false { return Item(kind: kind, name: name, installation: "disabled") }
            var item = Item(kind: kind, name: name,
                            installation: configuration == nil ? "provider-managed" : "configured", pluginID: pluginID)
            if let server {
                item.discovery = server.discoveryFailed ? "provider discovery failed"
                    : server.toolCount == 0 ? "no tools reported" : "\(server.toolCount) tools reported"
                switch server.authStatus {
                case "notLoggedIn": item.authorization = "provider sign-in required"
                case "oAuth":
                    if pluginID != nil {
                        item.authorization = "provider reports connector OAuth"
                    } else {
                        item.authorization = isolatedOAuth ? "provider reports profile OAuth" : "provider reports OAuth; profile isolation unverified"
                    }
                case "bearerToken": item.authorization = "provider reports bearer token configuration"
                case "unsupported": item.authorization = "provider does not expose OAuth"
                default: break
                }
            }
            return item
        }
        let direct = (servers ?? []).filter { $0.pluginID == nil }
        let names = Set(configured.keys).union(direct.map(\.name))
        let directItems = names.sorted().map { name in
            describe(name, configuration: configured[name], server: direct.first { $0.name == name })
        }
        let connectorItems = (servers ?? []).filter { $0.pluginID != nil }.map { server in
            describe(server.name, configuration: nil, server: server)
        }
        return directItems + connectorItems
    }

    func retainProfiles(_ ids: Set<UUID>) {
        let retained = reports.filter { ids.contains($0.key) }
        guard retained.count != reports.count else { return }
        reports = retained
        try? writeStatus()
    }

    private func publish(_ profile: Profile, _ items: [Item]) -> Bool {
        reports[profile.id] = Report(profileID: profile.id, checkedAt: Date(), items: items)
        do {
            try writeStatus()
            return true
        } catch {
            return false
        }
    }

    private func writeStatus() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(reports.values.sorted { $0.profileID.uuidString < $1.profileID.uuidString })
        try data.write(to: statusURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: statusURL.path)
    }
}
