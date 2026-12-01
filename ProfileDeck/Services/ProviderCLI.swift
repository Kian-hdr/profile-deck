import Foundation

/// Resolve only the two CLI layouts shipped inside the selected native client.
/// Callers that execute it must still validate the client bundle first.
enum ProviderCLI {
    static func executableURL(in appPath: String) -> URL? {
        let resources = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/Resources", isDirectory: true)
        for relativePath in ["codex-cli/bin/codex", "codex"] {
            let candidate = resources.appendingPathComponent(relativePath)
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }
}
