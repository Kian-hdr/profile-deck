import Foundation
import Darwin

/// A same-account recovery copy made before an existing profile is handed to a
/// differently versioned desktop client. It is never used as a second login.
enum ProfileVersionBackup {
    static func requireNoProviderProcess(for profile: Profile) async throws {
        for executable in ["codex", "ChatGPT"] {
            let result = try await ProcessRunner.run(executable: "/usr/bin/pgrep", arguments: ["-u", String(getuid()), "-x", executable], timeout: 5, maximumOutputBytes: 32_768)
            guard [0, 1].contains(result.exitCode), !result.truncated else { throw DeckError.message("Cannot establish whether this profile still has active provider processes.") }
            for text in String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isWhitespace) {
                guard let pid = Int32(text) else { continue }
                guard let identity = ProfileProcessInspection.readIdentity(pid: pid) else {
                    if Darwin.kill(pid, 0) == 0 { throw DeckError.message("A provider process could not be identified. Close all tasks in this profile before switching versions.") }
                    continue
                }
                if identity.home == profile.canonicalHome || identity.data == profile.canonicalData {
                    throw DeckError.message("This profile still has a running ChatGPT or Codex process. Close it normally before applying the version change.")
                }
            }
        }
    }

    static func create(for profile: Profile, selectedVersion: String, managerDirectory: URL) async throws -> URL {
        try await requireNoProviderProcess(for: profile)
        let held = try ProfileOperationLock(home: profile.canonicalHome)
        defer { withExtendedLifetime(held) {} }
        let files = FileManager.default
        let directory = managerDirectory.appendingPathComponent("Version Recovery", isDirectory: true)
            .appendingPathComponent(profile.id.uuidString, isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var complete = false
        defer { if !complete { try? files.removeItem(at: directory) } }
        for (name, path) in [("home", profile.canonicalHome), ("data", profile.canonicalData)] {
            let source = URL(fileURLWithPath: path)
            let destination = directory.appendingPathComponent(name, isDirectory: true)
            guard files.fileExists(atPath: path), !destination.path.hasPrefix(path + "/") else { throw DeckError.message("Cannot make a separate recovery copy of the profile.") }
            let copy = try await ProcessRunner.run(executable: "/bin/cp", arguments: ["-cR", "-P", "-p", source.path, destination.path], timeout: 600, maximumOutputBytes: 4096)
            guard copy.exitCode == 0 else { throw DeckError.message("The profile recovery copy failed. The selected version was left pending.") }
            // The APFS copy must contain the entire same-account tree, including
            // symlink leaves. Do not follow links into other accounts or shared folders.
            try await Task.detached(priority: .utility) {
                guard try manifest(source) == manifest(destination) else { throw DeckError.message("The recovery copy does not match the source file inventory.") }
            }.value
        }
        try await requireNoProviderProcess(for: profile)
        for database in ["state_5.sqlite", "thread_history_1.sqlite", "goals_1.sqlite"] {
            let original = URL(fileURLWithPath: profile.canonicalHome).appendingPathComponent(database)
            let backup = directory.appendingPathComponent("home").appendingPathComponent(database)
            guard files.fileExists(atPath: original.path) else { continue }
            let source = try await ProcessRunner.run(executable: "/usr/bin/shasum", arguments: ["-a", "256", original.path], timeout: 180, maximumOutputBytes: 4096)
            let copied = try await ProcessRunner.run(executable: "/usr/bin/shasum", arguments: ["-a", "256", backup.path], timeout: 180, maximumOutputBytes: 4096)
            guard source.exitCode == 0, copied.exitCode == 0, source.stdout.prefix(64) == copied.stdout.prefix(64) else {
                throw DeckError.message("The chat database recovery copy did not match the original.")
            }
            let check = try await ProcessRunner.run(executable: "/usr/bin/sqlite3", arguments: ["-readonly", backup.path, "PRAGMA quick_check(1);"], timeout: 180, maximumOutputBytes: 4096)
            guard check.exitCode == 0, String(decoding: check.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "ok" else { throw DeckError.message("The copied chat database did not pass integrity verification.") }
        }
        try await requireNoProviderProcess(for: profile)
        struct Receipt: Codable { var profileID: UUID; var home: String; var data: String; var priorApp: String; var priorVersion: String?; var selectedVersion: String; var verifiedAt: Date }
        let receipt = Receipt(profileID: profile.id, home: profile.canonicalHome, data: profile.canonicalData, priorApp: profile.appPath, priorVersion: profile.clientVersionID, selectedVersion: selectedVersion, verifiedAt: Date())
        try JSONEncoder().encode(receipt).write(to: directory.appendingPathComponent("recovery.json"), options: .atomic)
        complete = true
        return directory
    }

    private static func manifest(_ directory: URL) throws -> [String: String] {
        guard let path = realpath(directory.path, nil) else { throw DeckError.message("Cannot resolve the recovery directory.") }
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
        var didFail = false
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, errorHandler: { _, _ in didFail = true; return false }) else { throw DeckError.message("Cannot enumerate the recovery copy.") }
        var result: [String: String] = [:]
        for case let item as URL in entries {
            let relative = String(item.path.dropFirst(root.path.count + 1))
            let values = try item.resourceValues(forKeys: Set(keys))
            if values.isSymbolicLink == true {
                entries.skipDescendants()
                result[relative] = "link:" + (try FileManager.default.destinationOfSymbolicLink(atPath: item.path))
            } else if values.isDirectory == true { result[relative] = "directory" }
            else if values.isRegularFile == true { result[relative] = "file:\(values.fileSize ?? -1)" }
            else { result[relative] = "special" }
        }
        guard !didFail else { throw DeckError.message("The recovery inventory could not be read completely.") }
        return result
    }
}
