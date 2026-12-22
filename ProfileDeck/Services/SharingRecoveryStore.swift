import Foundation

struct ManagedMCPEntry: Codable, Sendable, Equatable {
    var originalValue: JSONValue
    var lastAppliedHash: String
}
struct ManagedMCPLedger: Codable, Sendable, Equatable {
    var version = 1
    var canonicalHome: String
    var sourceHome: String
    var entries: [String: ManagedMCPEntry] = [:]
}

struct LinkRecovery: Codable { var target: String; var source: String }
struct RecoveryRecord: Codable {
    var profile: Profile?; var kind: String; var worldSourcePath: String?; var instructionPath: String?; var previousText: String?; var appliedHash: String?
    var links: [LinkRecovery] = []; var previousValues: [String: JSONValue] = [:]; var appliedValues: [String: JSONValue] = [:]
    var previousLedger: ManagedMCPLedger?; var appliedLedger: ManagedMCPLedger?
}

/// Transaction records and managed MCP ownership use the private local recovery location.
/// The sharing actor owns the operation locks and determines when records are applied or restored.
struct SharingRecoveryStore {
    let recoveryRoot: URL
    private let files = FileManager.default

    func loadRecovery(transaction: ConfigurationTransaction) throws -> RecoveryRecord {
        guard let path = transaction.recoveryPath else { throw DeckError.message("This action has no recovery record.") }
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().path == recoveryRoot.resolvingSymlinksInPath().path else { throw DeckError.message("Recovery record is outside the private recovery folder.") }
        return try JSONDecoder().decode(RecoveryRecord.self, from: Data(contentsOf: url))
    }

    private func ledgerURL(profile: Profile) -> URL {
        recoveryRoot.deletingLastPathComponent().appendingPathComponent("Managed MCP", isDirectory: true).appendingPathComponent(SharingService.hash(Data(profile.canonicalHome.utf8)) + ".json")
    }
    func readLedger(profile: Profile) throws -> ManagedMCPLedger? {
        let url = ledgerURL(profile: profile)
        guard SharingService.pathExists(url) else { return nil }
        guard (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil,
              (try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 1_048_577 <= 1_048_576 else { throw DeckError.message("Managed MCP ownership record is invalid or too large.") }
        let ledger = try JSONDecoder().decode(ManagedMCPLedger.self, from: Data(contentsOf: url))
        guard ledger.version == 1, ledger.canonicalHome == profile.canonicalHome, ledger.entries.count <= 512 else { throw DeckError.message("Managed MCP ownership record does not match this profile.") }
        for (name, entry) in ledger.entries {
            try SharingService.validateComponent(name); try SharingService.validateMCP(entry.originalValue)
            guard entry.lastAppliedHash.count == 64, entry.lastAppliedHash.allSatisfy({ $0.isHexDigit }) else { throw DeckError.message("Managed MCP ownership hash is invalid.") }
        }
        return ledger
    }
    func writeLedger(_ ledger: ManagedMCPLedger?, profile: Profile) throws {
        let url = ledgerURL(profile: profile)
        guard (try? files.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw DeckError.message("Refusing to replace a linked MCP ownership record.") }
        if let ledger {
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try JSONEncoder().encode(ledger)
            guard data.count <= 1_048_576 else { throw DeckError.message("Managed MCP ownership record exceeds its bounded size.") }
            try data.write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
    }

    func updateRecovery(_ record: RecoveryRecord, transaction: ConfigurationTransaction) throws {
        guard let path = transaction.recoveryPath else { throw DeckError.message("Missing recovery record.") }
        try JSONEncoder().encode(record).write(to: URL(fileURLWithPath: path), options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
    }
    func saveRecovery(_ record: RecoveryRecord, title: String) throws -> ConfigurationTransaction {
        try files.createDirectory(at: recoveryRoot, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var transaction = ConfigurationTransaction(profileID: record.profile?.id ?? UUID(), title: title, detail: "Prepared; not yet applied.")
        let path = recoveryRoot.appendingPathComponent(transaction.id.uuidString + ".json")
        try JSONEncoder().encode(record).write(to: path, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)
        transaction.recoveryPath = path.path
        return transaction
    }
}
