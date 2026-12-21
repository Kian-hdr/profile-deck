import Foundation

/// The bundled stdio bridge uses the registered Codex home as caller identity.
struct MCPConnectionConfiguration {
    static let serverName = "profile_deck_threads"

    enum Format: String, CaseIterable, Identifiable {
        case json = "JSON"
        case toml = "Codex TOML"
        var id: Self { self }
    }

    /// Choose the canonical shared profile. If unavailable, use the oldest
    /// enabled registration so changing card order never changes the connection.
    static func defaultProfile(in profiles: [Profile], sourceHome: String) -> Profile? {
        let enabled = profiles.filter { $0.localThreadLinksEnabled != false }
        let canonicalSource = URL(fileURLWithPath: sourceHome).standardizedFileURL.resolvingSymlinksInPath().path
        return enabled.first { $0.canonicalHome == canonicalSource }
            ?? enabled.min { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    let executablePath: String
    let profileHome: String
    let registryPath: String

    var environment: [String: String] {
        ["CODEX_HOME": profileHome, "PROFILE_DECK_DATABASE": registryPath]
    }

    func text(format: Format) -> String? {
        switch format {
        case .json:
            let server: [String: Any] = ["command": executablePath, "args": [String](), "env": environment]
            let document = ["mcpServers": [Self.serverName: server]]
            guard let data = try? JSONSerialization.data(withJSONObject: document,
                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
            return String(data: data, encoding: .utf8)
        case .toml:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            func quote(_ value: String) -> String? {
                guard let data = try? encoder.encode(value) else { return nil }
                return String(data: data, encoding: .utf8)
            }
            guard let executable = quote(executablePath), let home = quote(profileHome),
                  let registry = quote(registryPath) else { return nil }
            return """
            [mcp_servers.\(Self.serverName)]
            command = \(executable)
            args = []

            [mcp_servers.\(Self.serverName).env]
            CODEX_HOME = \(home)
            PROFILE_DECK_DATABASE = \(registry)
            """
        }
    }
}
