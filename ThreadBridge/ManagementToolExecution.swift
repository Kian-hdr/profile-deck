import Foundation

extension VersionTool {
    private func text(_ name: String, _ arguments: [String: Any]) throws -> String {
        guard let value = arguments[name] as? String, value.count <= 4096 else { throw ClientLibraryError(message: "Invalid \(name).") }
        return value
    }

    private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        guard let result = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BridgeError.unavailable }
        return result
    }

    private func editableParameters(_ arguments: [String: Any], fields: [(input: String, parameter: String)]) -> [String: String] {
        var result: [String: String] = [:]
        for field in fields {
            if let value = safeBool(arguments[field.input]) { result[field.parameter] = String(value) }
        }
        return result
    }

    func run(_ arguments: [String: Any]) async throws -> [String: Any] {
        try validate(arguments)
        let document = try registryDocument()
        let candidates = try profileRecords(in: document)
        let caller = try registeredCaller(in: candidates)
        guard let callerID = caller.id else { throw BridgeError.unregisteredCaller }
        let directory = URL(fileURLWithPath: registryPath).deletingLastPathComponent()
        let library = ClientVersionLibrary(managerDirectory: directory)
        switch self {
        case .list: return ["versions": try library.list().map { try object($0) }]
        case .recent: return ["versions": try await ClientVersionLibrary.recentVersions()]
        case .retain:
            let path = try text("app_path", arguments)
            guard path.hasPrefix("/") else { throw ClientLibraryError(message: "Use an absolute local app path.") }
            return try object(library.retain(URL(fileURLWithPath: path), source: "Local signed bundle"))
        case .download:
            return try await object(library.download(version: text("version", arguments)))
        case .verify:
            let build = try library.verify(id: text("version_id", arguments))
            return ["version": try object(build), "signatureVerified": true, "behaviorVerified": false]
        case .qualify:
            guard let status = ClientQualification(rawValue: try text("status", arguments)) else { throw ClientLibraryError(message: "Unknown qualification status.") }
            return try object(library.qualify(id: text("version_id", arguments), status: status, note: text("note", arguments), name: arguments["display_name"] as? String))
        case .listProfiles:
            let values = try candidates.map { try safeProfile($0, document: document) }.sorted {
                ($0["manualOrder"] as? Int ?? 0) < ($1["manualOrder"] as? Int ?? 0)
            }
            return ["profiles": values, "callerProfileId": callerID.uuidString.lowercased()]
        case .profileStatus:
            let profile = try targetProfile(arguments["profile_id"], in: candidates)
            let nativeState: String = try await MainActor.run {
                let native = try instanceList()
                let records = native["instances"] as? [[String: Any]] ?? []
                let client = records.first { $0["profileId"] as? String == profile.id?.uuidString.lowercased() }
                return client?["nativeClient"] as? String ?? "unverified"
            }
            return ["profile": try safeProfile(profile, document: document), "nativeClient": nativeState]
        case .profileUsage:
            let profile = try targetProfile(arguments["profile_id"], in: candidates)
            return ["profileId": profile.id!.uuidString.lowercased(), "usage": safeUsage(profile: profile, document: document)]
        case .getSettings: return ["settings": safeSettings(document)]
        default:
            guard let id = UUID(uuidString: try text("request_id", arguments)) else { throw ClientLibraryError(message: "Use a unique request ID.") }
            let queue = ClientVersionRequests(managerDirectory: directory)
            if self == .status { return try object(queue.status(id: id, callerID: callerID)) }
            let action: ClientVersionRequest.Action
            var profileID: UUID?, buildID: String?, name: String?
            var parameters: [String: String] = [:]
            switch self {
            case .create:
                action = .create
                let version = arguments["version_id"] as? String ?? "latest"
                buildID = version.lowercased() == "latest" ? "latest" : version
                name = try text("name", arguments)
                if buildID != "latest" { _ = try library.build(id: buildID!) }
                parameters = editableParameters(arguments, fields: Array(profileEditBooleanFields.filter { $0.input == "automatic_sharing" || $0.input == "start_at_login" }))
                if let color = arguments["color"] as? String { parameters["color"] = color }
                if let auth = arguments["auth_mode"] as? String { parameters["authMode"] = auth }
                let adopting = safeBool(arguments["adopt_existing"]) == true
                if adopting {
                    guard buildID == "latest",
                          let home = arguments["home_path"] as? String, home.hasPrefix("/"),
                          let data = arguments["data_path"] as? String, data.hasPrefix("/"),
                          ProfileProcessInspection.canonical(home) != ProfileProcessInspection.canonical(data) else {
                        throw ClientLibraryError(message: "Adoption requires distinct absolute home_path and data_path and the Latest version.")
                    }
                    parameters["adoptExisting"] = "true"
                    parameters["homePath"] = home
                    parameters["dataPath"] = data
                } else if arguments["home_path"] != nil || arguments["data_path"] != nil {
                    throw ClientLibraryError(message: "Do not provide account paths when creating an isolated profile.")
                }
            case .select:
                action = .select; profileID = try targetProfile(arguments["profile_id"], in: candidates).id
                let version = try text("version", arguments)
                if version.caseInsensitiveCompare("Latest") == .orderedSame { buildID = "latest" }
                else { buildID = try await library.download(version: version).id }
            case .open, .quit, .probe, .activate, .restart, .editInUI, .editProfile, .removeProfile, .reorderProfile, .refreshBilling, .disconnectBilling, .billingStatus:
                profileID = try targetProfile(arguments["profile_id"], in: candidates).id
                switch self {
                case .open: action = .open
                case .quit:
                    guard profileID != callerID else { throw ClientLibraryError(message: "Use another registered profile to quit this instance and obtain its receipt.") }
                    action = .quit
                case .probe: action = .probe
                case .activate: action = .activate
                case .restart:
                    guard profileID != callerID else { throw ClientLibraryError(message: "Use another registered profile to restart this instance and obtain its receipt.") }
                    action = .restart
                case .editInUI: action = .editInUI
                case .refreshBilling: action = .refreshBilling
                case .disconnectBilling: action = .disconnectBilling
                case .billingStatus: action = .billingStatus
                case .editProfile:
                    action = .editProfile
                    parameters = editableParameters(arguments, fields: profileEditBooleanFields)
                    if let name = arguments["name"] as? String { parameters["name"] = name }
                    if let color = arguments["color"] as? String { parameters["color"] = color }
                    guard !parameters.isEmpty else { throw ClientLibraryError(message: "Supply at least one editable profile setting.") }
                case .removeProfile:
                    action = .removeProfile
                    guard safeBool(arguments["confirmed"]) == true else { throw ClientLibraryError(message: "Confirm removal of the profile's registration only.") }
                    guard profileID != callerID else { throw ClientLibraryError(message: "Use another registered profile to remove this registration and obtain its receipt.") }
                    parameters["confirmed"] = "true"
                case .reorderProfile:
                    action = .reorderProfile
                    if let before = arguments["before_profile_id"] {
                        let target = try targetProfile(before, in: candidates)
                        guard let beforeID = target.id, beforeID != profileID else { throw ClientLibraryError(message: "Choose a different destination profile.") }
                        parameters["beforeProfileID"] = beforeID.uuidString.lowercased()
                    }
                default: throw BridgeError.unsupported
                }
            case .reorderVersion:
                action = .reorderVersion
                buildID = try text("version_id", arguments)
                _ = try library.build(id: buildID!)
                if let before = arguments["before_version_id"] as? String {
                    guard before != buildID else { throw ClientLibraryError(message: "Choose a different destination version.") }
                    _ = try library.build(id: before)
                    parameters["beforeVersionID"] = before
                }
            case .refresh: action = .refresh
            case .resetFloatingTabs: action = .resetFloatingTabs
            case .showManager: action = .showManager
            case .showSwitcher: action = .showSwitcher
            case .setLaunchAtLogin, .setAllNativeMenuBarIcons:
                action = self == .setLaunchAtLogin ? .setLaunchAtLogin : .setAllNativeMenuBarIcons
                guard let enabled = safeBool(arguments["enabled"]) else { throw ClientLibraryError(message: "Supply enabled as a boolean.") }
                parameters["enabled"] = String(enabled)
            case .updateSettings:
                action = .updateSettings
                if let key = safeNumber(arguments["shortcut_key_code"]), !(0...127).contains(key) || key == 53 { throw ClientLibraryError(message: "Use a shortcut key code from 0 to 127 other than Escape.") }
                if let value = safeNumber(arguments["shortcut_modifiers"]) {
                    let mask = Int(value), allowed = 256 | 512 | 2048 | 4096
                    guard mask > 0, (mask & ~allowed) == 0, (mask & (256 | 2048 | 4096)) != 0 else { throw ClientLibraryError(message: "Shortcut modifiers must include command, option or control and use supported bits.") }
                }
                parameters = editableParameters(arguments, fields: settingsBooleanFields)
                for field in settingsNumberFields {
                    if let number = safeNumber(arguments[field.input]) { parameters[field.parameter] = String(Int(number)) }
                }
                if let appearance = arguments["appearance"] as? String { parameters["appearance"] = appearance }
                guard !parameters.isEmpty else { throw ClientLibraryError(message: "Supply at least one editable app setting.") }
            default: throw BridgeError.unsupported
            }
            let request = ClientVersionRequest(id: id, callerID: callerID, action: action, profileID: profileID, versionID: buildID, name: name, createdAt: Date(), parameters: parameters.isEmpty ? nil : parameters)
            let result = try queue.enqueue(request)
            DistributedNotificationCenter.default().postNotificationName(ClientVersionRequests.notification, object: nil, userInfo: nil, deliverImmediately: true)
            return try object(result)
        }
    }
}
