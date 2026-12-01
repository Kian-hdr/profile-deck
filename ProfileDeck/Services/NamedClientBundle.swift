import Foundation
import CryptoKit

/// An unchanged, locally cloned official bundle gives each process a distinct
/// Dock filename while retaining the provider's code signature and identity.
enum NamedClientBundle {
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Profile Deck/Named Clients", isDirectory: true)

    static func bundleURL(for profile: Profile) throws -> URL {
        let key = try signatureKey(for: profile.appPath)
        return profileRoot(for: profile).appendingPathComponent(key, isDirectory: true)
            .appendingPathComponent(safeName(profile.name) + ".app", isDirectory: true)
    }

    static func prepare(for profile: Profile) async throws -> URL {
        let files = FileManager.default
        let destination = try bundleURL(for: profile)
        let sourceKey = try signatureKey(for: profile.appPath)
        if files.fileExists(atPath: destination.path) {
            do {
                var cached = profile; cached.appPath = destination.path
                try await NativeAdapter.validateClient(profile: cached)
                guard try signatureKey(for: destination.path) == sourceKey else {
                    throw DeckError.message("The named client copy is out of date.")
                }
                pruneOldCopies(for: profile, keeping: destination)
                return destination
            } catch {
                // This is a manager-owned copy, never an account directory.
                try files.removeItem(at: destination)
            }
        }

        try files.createDirectory(at: root, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.createDirectory(at: profileRoot(for: profile), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try files.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staged = destination.deletingLastPathComponent()
            .appendingPathComponent(safeName(profile.name) + ".staging-" + UUID().uuidString + ".app")
        defer { try? files.removeItem(at: staged) }
        let copy = try await ProcessRunner.run(executable: "/bin/cp", arguments: ["-cR", profile.appPath, staged.path],
                                               timeout: 180, maximumOutputBytes: 4096)
        guard copy.exitCode == 0 else {
            throw DeckError.message("macOS could not make a signature-preserving named copy of the client.")
        }
        var candidate = profile; candidate.appPath = staged.path
        try await NativeAdapter.validateClient(profile: candidate)
        guard try signatureKey(for: staged.path) == sourceKey else {
            throw DeckError.message("The named client copy did not match the installed client.")
        }
        try files.moveItem(at: staged, to: destination)
        pruneOldCopies(for: profile, keeping: destination)
        return destination
    }

    static func contains(executable: String, for profile: Profile, originalExecutable: String) -> Bool {
        let url = URL(fileURLWithPath: executable).standardizedFileURL
        guard url.lastPathComponent == URL(fileURLWithPath: originalExecutable).lastPathComponent,
              url.deletingLastPathComponent().lastPathComponent == "MacOS",
              url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Contents" else { return false }
        let bundle = url.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" &&
            bundle.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL.path == profileRoot(for: profile).standardizedFileURL.path
    }

    private static func profileRoot(for profile: Profile) -> URL {
        root.appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
    }

    private static func signatureKey(for appPath: String) throws -> String {
        let resources = URL(fileURLWithPath: appPath).appendingPathComponent("Contents/_CodeSignature/CodeResources")
        let data = try Data(contentsOf: resources, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func safeName(_ name: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:").union(.controlCharacters)
        let cleaned = String(String.UnicodeScalarView(name.unicodeScalars.map { forbidden.contains($0) ? "-" : $0 }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(cleaned.prefix(64)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return limited.isEmpty ? "Profile" : limited
    }

    static func pruneOldCopies(for profile: Profile, keeping destination: URL, storageRoot: URL = root) {
        let files = FileManager.default
        let ownedRoot = storageRoot.appendingPathComponent(profile.id.uuidString.lowercased(), isDirectory: true)
        guard (try? ownedRoot.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let versions = try? files.contentsOfDirectory(at: ownedRoot, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for version in versions where version.hasDirectoryPath {
            guard (try? version.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false else { continue }
            guard let bundles = try? files.contentsOfDirectory(at: version, includingPropertiesForKeys: nil) else { continue }
            for bundle in bundles where bundle.pathExtension == "app" && bundle.standardizedFileURL.path != destination.standardizedFileURL.path {
                try? files.removeItem(at: bundle)
            }
            if version.standardizedFileURL.path != destination.deletingLastPathComponent().standardizedFileURL.path {
                try? files.removeItem(at: version)
            }
        }
    }
}
