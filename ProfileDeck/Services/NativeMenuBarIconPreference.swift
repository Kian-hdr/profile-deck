import Foundation
import Darwin

/// A separate Codex home gives each native instance its own desktop setting.
/// The provider's versioned config API owns config.toml. The older global-state
/// value is mirrored only when it already exists, until the client migrates it.
actor NativeMenuBarIconPreference {
    typealias RuntimeCheck = @Sendable (Profile) async -> RuntimeSnapshot
    typealias RPCCall = @Sendable (Profile, String, JSONValue) async throws -> JSONValue

    enum Result: Equatable { case applied, deferred }
    private static let key = "mac-menu-bar-enabled"
    private static let keyPath = "desktop.mac-menu-bar-enabled"
    private let runtime: RuntimeCheck
    private let rpc: RPCCall

    init(runtime: @escaping RuntimeCheck = { await NativeAdapter().snapshot(profile: $0) },
         rpc: @escaping RPCCall = { profile, method, params in
             let client = ProviderRPC(profile: profile)
             do {
                 let result = try await client.call(method: method, params: params)
                 await client.close()
                 return result
             } catch {
                 await client.close()
                 throw error
             }
         }) {
        self.runtime = runtime
        self.rpc = rpc
    }

    static func storedVisibility(for profile: Profile) throws -> Bool {
        if let value = try desktopVisibilityInConfig(for: profile) { return value }
        return try legacyVisibility(for: profile) ?? true
    }

    func apply(_ visible: Bool, to profile: Profile) async throws -> Result {
        guard await runtime(profile).state == .closed else { return .deferred }
        _ = try Self.legacyState(for: profile)
        let before = try await readConfiguration(profile)
        guard await runtime(profile).state == .closed else { return .deferred }
        if before.visible != visible {
            _ = try await rpc(profile, "config/batchWrite", .object([
                "expectedVersion": .string(before.version),
                "filePath": .string(Self.configURL(for: profile).path),
                "reloadUserConfig": .bool(false),
                "edits": .array([.object([
                    "keyPath": .string(Self.keyPath),
                    "value": .bool(visible),
                    "mergeStrategy": .string("replace")
                ])])
            ]))
            let checked = try await readConfiguration(profile)
            guard checked.visible == visible else {
                throw DeckError.message("The native client did not confirm the menu bar icon setting.")
            }
        }
        try Self.mirrorLegacyValueIfPresent(visible, for: profile)
        return .applied
    }

    private func readConfiguration(_ profile: Profile) async throws -> (visible: Bool, version: String) {
        let response = try await rpc(profile, "config/read", .object(["includeLayers": .bool(true)]))
        guard let layers = response["layers"].array,
              let layer = layers.first(where: {
                  $0["name"]["type"].string == "user" &&
                  $0["name"]["file"].string == Self.configURL(for: profile).path
              }),
              let version = layer["version"].string,
              let config = layer["config"].object else {
            throw DeckError.message("The native client did not expose a versioned user settings layer.")
        }
        let desktop = config["desktop"]?.object ?? [:]
        guard let value = desktop[Self.key] else { return (true, version) }
        guard let visible = value.bool else {
            throw DeckError.message("The native menu bar setting has an unexpected value.")
        }
        return (visible, version)
    }

    private static func configURL(for profile: Profile) -> URL {
        URL(fileURLWithPath: profile.canonicalHome).appendingPathComponent("config.toml")
    }

    private static func desktopVisibilityInConfig(for profile: Profile) throws -> Bool? {
        let url = configURL(for: profile)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard data.count <= 1_000_000, let text = String(data: data, encoding: .utf8) else {
            throw DeckError.message("The native settings file could not be read safely.")
        }
        var inDesktop = false
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inDesktop = line == "[desktop]"
                continue
            }
            guard inDesktop, let separator = line.firstIndex(of: "="),
                  line[..<separator].trimmingCharacters(in: .whitespaces) == key else { continue }
            let value = line[line.index(after: separator)...].split(separator: "#", maxSplits: 1)[0]
                .trimmingCharacters(in: .whitespaces)
            if value == "true" { return true }
            if value == "false" { return false }
            throw DeckError.message("The native menu bar setting has an unexpected value.")
        }
        return nil
    }

    private static func legacyURL(for profile: Profile) -> URL {
        URL(fileURLWithPath: profile.canonicalHome).appendingPathComponent(".codex-global-state.json")
    }

    private static func legacyState(for profile: Profile) throws -> [String: Any]? {
        let url = legacyURL(for: profile)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard url.path == url.resolvingSymlinksInPath().path else {
            throw DeckError.message("The older native settings file is linked elsewhere.")
        }
        let data = try Data(contentsOf: url)
        guard data.count < 10_000_000,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DeckError.message("The older native settings file could not be read safely.")
        }
        return object
    }

    private static func legacyVisibility(for profile: Profile) throws -> Bool? {
        guard let value = try legacyState(for: profile)?[key] else { return nil }
        guard let visible = value as? Bool else {
            throw DeckError.message("The older native menu bar setting has an unexpected value.")
        }
        return visible
    }

    private static func mirrorLegacyValueIfPresent(_ visible: Bool, for profile: Profile) throws {
        guard var object = try legacyState(for: profile), object[key] != nil else { return }
        if object[key] as? Bool == visible { return }
        object[key] = visible
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let url = legacyURL(for: profile)
        let mode = (try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.int16Value ?? 0o600
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".profile-deck-menu-icon-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw DeckError.message("The older native settings file could not be prepared.")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }
        try data.write(to: temporary)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: temporary.path)
        let handle = try FileHandle(forWritingTo: temporary)
        try handle.synchronize()
        try handle.close()
        guard Darwin.rename(temporary.path, url.path) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }
}
