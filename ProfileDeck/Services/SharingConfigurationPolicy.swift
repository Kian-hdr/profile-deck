import Foundation
import CryptoKit

extension SharingService {
    static func pathExists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) || (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil }
    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func equal(_ a: JSONValue, _ b: JSONValue) -> Bool {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(a)) == (try? encoder.encode(b))
    }
    static func value(in values: [String: JSONValue], key: String) -> JSONValue {
        var current = JSONValue.object(values)
        var components: [String] = []; var component = ""; var quoted = false
        for character in key {
            if character == "\"" { quoted.toggle() }
            else if character == "." && !quoted { components.append(component); component = "" }
            else { component.append(character) }
        }
        components.append(component)
        for component in components { current = current.object?[component] ?? .null }
        // The retained provider encodes TOML desktop contrast numbers using a
        // serde_json integer wrapper in its user-layer read response. Normalize
        // only these known numeric leaves for comparisons and recovery writes.
        if key == "desktop.appearanceLightChromeTheme.contrast" || key == "desktop.appearanceDarkChromeTheme.contrast",
           let object = current.object, object.count == 1,
           let digits = object["$serde_json::private::Number"]?.string,
           digits.range(of: #"^[0-9]+(?:\.0+)?$"#, options: .regularExpression) != nil,
           let number = Double(digits), number.isFinite, (0...100).contains(number) {
            return .number(number)
        }
        return current
    }
    static func validatePluginIdentifier(_ value: String) throws {
        guard !value.isEmpty, !value.hasPrefix("-"), !value.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "\\" }) else { throw DeckError.message("Unsupported plugin identifier.") }
    }
    static func validateComponent(_ value: String) throws {
        guard !value.isEmpty, value.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-" )).contains($0) }) else { throw DeckError.message("Integration identifiers must contain only letters, numbers, hyphens and underscores.") }
    }
    static func qualifiesForAutomaticMCPSharing(_ value: JSONValue) -> Bool {
        guard let fields = value.object, fields["enabled"]?.bool != false,
              fields["command"] == nil, fields["env_vars"] == nil,
              let endpoint = fields["url"]?.string, URLComponents(string: endpoint)?.scheme == "https" else {
            return false
        }
        return (try? validateMCP(value)) != nil
    }

    static func validateMCP(_ value: JSONValue) throws {
        if case .null = value { return }
        guard let definition = value.object else { throw DeckError.message("MCP definition must be a table.") }
        let allowed: Set<String> = ["command", "args", "cwd", "enabled", "startup_timeout_sec", "tool_timeout_sec", "enabled_tools", "disabled_tools", "env_vars", "bearer_token_env_var", "url"]
        guard Set(definition.keys).isSubset(of: allowed) else { throw DeckError.message("This MCP includes private or unsupported fields. Configure its account-specific connection in the native client.") }
        if let field = definition["url"] {
            guard let string = field.string, let url = URLComponents(string: string),
                  ["https", "http"].contains(url.scheme ?? ""), url.host != nil,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  !sensitiveArgument(string) else { throw DeckError.message("Credential-bearing or unsupported MCP URLs cannot be shared.") }
            let ordinaryEndpoint = url.path.isEmpty || url.path == "/" || url.path.range(of: "^/(v[0-9]+/)?(mcp|sse)/?$", options: .regularExpression) != nil
            guard ordinaryEndpoint, url.host?.split(separator: ".").allSatisfy({ $0.count < 32 }) == true else { throw DeckError.message("This MCP URL may contain an account-specific access path. Keep it in the native profile's connection settings.") }
        }
        if let field = definition["command"] {
            guard let command = field.string, !command.isEmpty, !command.contains(where: { $0.isWhitespace }),
                  !sensitiveArgument(command) else { throw DeckError.message("MCP command must be an executable name or path without inline credentials.") }
        }
        if let field = definition["cwd"] {
            guard let path = field.string, path.hasPrefix("/"), !path.contains("\0") else { throw DeckError.message("MCP working directory must be an absolute local path.") }
        }
        if let field = definition["enabled"], field.bool == nil { throw DeckError.message("MCP enabled must be true or false.") }
        for key in ["startup_timeout_sec", "tool_timeout_sec"] {
            if let field = definition[key] { guard case .number(let n) = field, n.isFinite, n >= 0 else { throw DeckError.message("MCP timeouts must be nonnegative numbers.") } }
        }
        for key in ["env_vars", "enabled_tools", "disabled_tools"] {
            if let field = definition[key] {
                guard let list = field.array, list.allSatisfy({ item in
                    guard let text = item.string, !text.isEmpty else { return false }
                    let expression = key == "env_vars" ? "^[A-Za-z_][A-Za-z0-9_]*$" : "^[A-Za-z_][A-Za-z0-9_.:-]*$"
                    return text.range(of: expression, options: .regularExpression) != nil
                }) else { throw DeckError.message("MCP reference lists must contain names, never credential values.") }
            }
        }
        if let field = definition["bearer_token_env_var"] {
            guard let name = field.string, name.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil else { throw DeckError.message("MCP authentication must reference a per-profile environment variable name.") }
        }
        if let field = definition["args"] {
            guard let values = field.array else { throw DeckError.message("MCP arguments must be a list of reviewed non-secret launch arguments.") }
            let executable = definition["command"]?.string.map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
            let switches: Set<String> = ["-y", "--yes", "--stdio", "--quiet", "--no-progress", "--offline", "--no-cache"]
            let subcommands: Set<String> = ["serve", "server", "stdio", "mcp", "run", "start"]
            var expectsTransport = false
            var consumedPackageSelector = false
            for value in values {
                guard let argument = value.string, !argument.isEmpty, !argument.contains("\0"), !argument.contains("\n"), !sensitiveArgument(argument) else {
                    throw DeckError.message("MCP arguments may contain credentials. Use per-profile credential references.")
                }
                if expectsTransport {
                    guard ["stdio", "sse", "streamable-http"].contains(argument) else { throw DeckError.message("Unsupported MCP transport argument.") }
                    expectsTransport = false; continue
                }
                if argument == "--transport" { expectsTransport = true; continue }
                if argument.hasPrefix("--transport=") {
                    guard ["stdio", "sse", "streamable-http"].contains(String(argument.dropFirst(12))) else { throw DeckError.message("Unsupported MCP transport argument.") }
                    continue
                }
                if switches.contains(argument) || subcommands.contains(argument) { continue }
                if argument.hasPrefix("-") {
                    throw DeckError.message("An unreviewed MCP option cannot be shared automatically. Configure this definition in the native client.")
                }
                // Script/resource paths identify existing local material; never copy inline shell
                // programs, arbitrary positional payloads or guessed credential arguments.
                if argument.hasPrefix("/"), FileManager.default.fileExists(atPath: argument) { continue }
                if !consumedPackageSelector, ["npx", "uvx"].contains(executable), argument.range(of: "^(@[A-Za-z0-9_.-]+/)?[A-Za-z0-9][A-Za-z0-9_.-]*(@[A-Za-z0-9_.+-]+)?$", options: .regularExpression) != nil { consumedPackageSelector = true; continue }
                throw DeckError.message("An opaque MCP argument cannot be classified as non-secret. Keep this connection profile-specific in the native client.")
            }
            guard !expectsTransport else { throw DeckError.message("MCP transport option has no value.") }
        }
    }

    private static func sensitiveArgument(_ value: String) -> Bool {
        let lower = value.lowercased()
        let markers = ["credential", "token", "password", "passwd", "secret", "api_key", "api-key", "apikey", "authorization", "bearer", "cookie", "session-key", "session_key", "access-key", "access_key", "private-key", "private_key", "client-key", "client_key", "--auth", "--key", "--header", "sk-", "-----begin"]
        if markers.contains(where: lower.contains) { return true }
        // Common structured tokens and long opaque payloads are never useful launch flags.
        if value.range(of: "^[A-Za-z0-9_-]{12,}\\.[A-Za-z0-9_-]{12,}\\.[A-Za-z0-9_-]+$", options: .regularExpression) != nil { return true }
        return value.range(of: "^[A-Za-z0-9_+/=-]{32,}$", options: .regularExpression) != nil
    }
}
