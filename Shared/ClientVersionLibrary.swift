import Foundation
import CryptoKit
import Darwin

/// Qualification is a human or probe observation, independent of bundle trust.
enum ClientQualification: String, Codable, CaseIterable, Sendable {
    case untested = "Untested", working = "Verified working", failing = "Failing", limited = "Mixed / limited"
    var symbol: String {
        switch self { case .untested: "questionmark.circle"; case .working: "checkmark.circle.fill"; case .failing: "xmark.circle.fill"; case .limited: "exclamationmark.triangle.fill" }
    }
}

struct ClientBuild: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var version: String
    var build: String
    var codexVersion: String
    var architecture: String
    var bundlePath: String
    var source: String
    var verifiedAt: Date
    var qualification: ClientQualification = .untested
    var qualificationNote: String = ""
    var qualifiedAt: Date?
    var lastProbe: ClientVersionProbe?
    var label: String { "ChatGPT \(version) (\(build))" }
}

struct ClientVersionProbe: Codable, Hashable, Sendable {
    var profileName: String
    var passed: Bool
    var detail: String
    var checkedAt = Date()
}

struct ClientLibraryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Each retained build is independently addressable. The UI and bridge use the
/// same signed-bundle checks and atomic, locked qualification records.
struct ClientVersionLibrary: Sendable {
    let root: URL
    private var files: FileManager { FileManager.default }
    private static let signatureRequirement = "=identifier \"com.openai.codex\" and anchor apple generic and certificate leaf[subject.OU] = \"2DC432GLL2\""

    init(managerDirectory: URL) { root = managerDirectory.standardizedFileURL.resolvingSymlinksInPath().appendingPathComponent("Client Versions", isDirectory: true) }

    func list() throws -> [ClientBuild] {
        guard files.fileExists(atPath: root.path) else { return [] }
        return try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            .filter { !$0.lastPathComponent.hasPrefix(".") }
            .map { directory in
                let record = try JSONDecoder().decode(ClientBuild.self, from: Data(contentsOf: directory.appendingPathComponent("build.json")))
                let values = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let bundle = directory.appendingPathComponent("ChatGPT.app")
                let bundleValues = try bundle.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                let expected = bundle.resolvingSymlinksInPath().path
                guard directory.lastPathComponent == record.id,
                      record.id.range(of: #"^[a-f0-9]{64}$"#, options: .regularExpression) != nil,
                      values.isDirectory == true, values.isSymbolicLink == false,
                      bundleValues.isDirectory == true, bundleValues.isSymbolicLink == false,
                      URL(fileURLWithPath: record.bundlePath).resolvingSymlinksInPath().path == expected else {
                    throw ClientLibraryError(message: "A retained version has an invalid storage location.")
                }
                return record
            }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
    }

    func build(id: String) throws -> ClientBuild {
        guard let version = try list().first(where: { $0.id == id }) else {
            throw ClientLibraryError(message: "The selected version is no longer in the library.")
        }
        return version
    }

    func inspect(_ app: URL, source: String) throws -> ClientBuild {
        let app = app.standardizedFileURL.resolvingSymlinksInPath()
        guard app.pathExtension == "app", let bundle = Bundle(url: app), bundle.bundleIdentifier == "com.openai.codex",
              let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              let cli = ProviderCLI.executableURL(in: app.path), let executable = bundle.executableURL else {
            throw ClientLibraryError(message: "Select a complete official ChatGPT desktop app.")
        }
        _ = try Self.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", Self.signatureRequirement, app.path])
        let arch = try Self.run("/usr/bin/lipo", ["-archs", executable.path]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard arch.split(separator: " ").contains("arm64") else { throw ClientLibraryError(message: "This build does not support Apple silicon.") }
        let cliVersion = try Self.run(cli.path, ["--version"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let identity = try Self.codeIdentity(app)
        return ClientBuild(id: identity, version: version, build: build, codexVersion: cliVersion,
                           architecture: arch, bundlePath: app.path, source: source, verifiedAt: Date())
    }

    static func codeIdentity(_ app: URL) throws -> String {
        let resources = try Data(contentsOf: app.appendingPathComponent("Contents/_CodeSignature/CodeResources"), options: .mappedIfSafe)
        return SHA256.hash(data: resources).map { String(format: "%02x", $0) }.joined()
    }

    func retain(_ app: URL, source: String) throws -> ClientBuild {
        let original = try inspect(app, source: source)
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let destination = root.appendingPathComponent(original.id, isDirectory: true)
        if files.fileExists(atPath: destination.path) {
            let existing = try build(id: original.id)
            let verified = try inspect(URL(fileURLWithPath: existing.bundlePath), source: existing.source)
            guard verified.id == original.id, verified.build == original.build else { throw ClientLibraryError(message: "The stored build failed its identity check.") }
            return existing
        }
        let stage = root.appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        let stagedApp = stage.appendingPathComponent("ChatGPT.app")
        _ = try Self.run("/bin/cp", ["-cR", original.bundlePath, stagedApp.path], timeout: 180)
        var retained = try inspect(stagedApp, source: source)
        guard retained.id == original.id, retained.version == original.version, retained.build == original.build else {
            throw ClientLibraryError(message: "The signed copy does not match the selected app.")
        }
        retained.bundlePath = destination.appendingPathComponent("ChatGPT.app").path
        try JSONEncoder().encode(retained).write(to: stage.appendingPathComponent("build.json"), options: .atomic)
        return try locked {
            if files.fileExists(atPath: destination.path) { return try build(id: retained.id) }
            try files.moveItem(at: stage, to: destination)
            return retained
        }
    }

    static func downloadURL(version: String) throws -> URL {
        guard version.range(of: #"^[0-9]{2}\.[0-9]{3,4}\.[0-9]{4,6}$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://persistent.oaistatic.com/codex-app-prod/ChatGPT-darwin-arm64-\(version).zip") else {
            throw ClientLibraryError(message: "Enter an exact desktop version, such as 26.1212.42035.")
        }
        return url
    }

    func download(version: String) async throws -> ClientBuild {
        let url = try Self.downloadURL(version: version)
        let (downloaded, response) = try await URLSession.shared.download(from: url)
        defer { try? files.removeItem(at: downloaded) }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.url == url else { throw ClientLibraryError(message: "The official download did not return the requested version.") }
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stage = root.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }
        _ = try Self.run("/usr/bin/ditto", ["-x", "-k", downloaded.path, stage.path], timeout: 180)
        let bundle = stage.appendingPathComponent("ChatGPT.app")
        let candidate = try inspect(bundle, source: url.absoluteString)
        guard candidate.version == version else { throw ClientLibraryError(message: "The downloaded bundle version does not match the request.") }
        return try retain(bundle, source: url.absoluteString)
    }

    func verify(id: String) throws -> ClientBuild {
        let record = try build(id: id)
        let checked = try inspect(URL(fileURLWithPath: record.bundlePath), source: record.source)
        guard checked.id == record.id, checked.version == record.version, checked.build == record.build else {
            throw ClientLibraryError(message: "The retained signed bundle identity changed.")
        }
        return try locked {
            var current = try build(id: id)
            current.verifiedAt = checked.verifiedAt
            try JSONEncoder().encode(current).write(to: root.appendingPathComponent(id).appendingPathComponent("build.json"), options: .atomic)
            return current
        }
    }

    func qualify(id: String, status: ClientQualification, note: String) throws -> ClientBuild {
        guard note.count <= 4_000 else { throw ClientLibraryError(message: "Keep the qualification note under 4,000 characters.") }
        return try locked {
            var record = try build(id: id)
            // All statuses remain explicitly attributed to a manual observation.
            record.qualification = status
            record.qualificationNote = note
            record.qualifiedAt = Date()
            let metadata = root.appendingPathComponent(id).appendingPathComponent("build.json")
            try JSONEncoder().encode(record).write(to: metadata, options: .atomic)
            return record
        }
    }

    func recordProbe(id: String, evidence: ClientVersionProbe) throws {
        try locked {
            var record = try build(id: id)
            record.lastProbe = evidence
            try JSONEncoder().encode(record).write(to: root.appendingPathComponent(id).appendingPathComponent("build.json"), options: .atomic)
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        let lock = root.appendingPathComponent(".lock")
        let fd = Darwin.open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw ClientLibraryError(message: "Cannot open the version library lock.") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ClientLibraryError(message: "Another version-library operation is finishing. Try again.") }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 30) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("OPENAI_") && !$0.key.hasPrefix("CODEX_") }
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        if process.isRunning { process.terminate(); throw ClientLibraryError(message: "The version inspection timed out.") }
        guard process.terminationStatus == 0 else { throw ClientLibraryError(message: "The version artifact failed \(URL(fileURLWithPath: executable).lastPathComponent) verification.") }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
