import Foundation

enum HealthState: String, Codable, CaseIterable, Sendable { case shared = "Shared", pending = "Refresh needed", signIn = "Sign-in needed", unavailable = "Unavailable", conflict = "Conflict", error = "Error", unchecked = "Not checked" }

enum IntegrationKind: String, Codable, CaseIterable, Sendable { case plugin = "Plugins", mcp = "MCP servers", connector = "Connectors" }

struct SharedWorld: Codable, Sendable {
    var version = 1
    var sourceHome: String
    var workspacePaths: [String] = []
    var memoryOwnerID: UUID?
    var revision = UUID().uuidString
    var managedMCPNames: [String] = []
    var managedPreferenceKeys: [String] = ["model", "model_reasoning_effort", "model_verbosity", "personality", "instructions", "developer_instructions"]
    var updatedAt = Date()
    static var initial: SharedWorld { SharedWorld(sourceHome: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex").path) }
}
struct SharedResource: Identifiable, Codable, Sendable {
    var id: String
    var name: String
    var sourcePath: String
    var targetPath: String
    var state: HealthState
    var detail: String
    var revision: String?
}
struct SharedInspection: Codable, Sendable {
    var profileID: UUID
    var resources: [SharedResource]
    var checkedAt = Date()
    var summary: HealthState { resources.contains(where: { $0.state == .conflict || $0.state == .error }) ? .conflict : resources.contains(where: { $0.state != .shared }) ? .pending : .shared }
}
struct IntegrationStatus: Identifiable, Codable, Sendable {
    var id: String
    var name: String
    var kind: IntegrationKind
    var source = ""
    var version: String?
    var desiredEnabled = true
    var profileID: UUID?
    var installed: HealthState = .unchecked
    var discovery: HealthState = .unchecked
    var authorization: HealthState = .unchecked
    var compatibility: HealthState = .unchecked
    var functional: HealthState = .unchecked
    var refresh: HealthState = .unchecked
    var detail = ""
    var checkedAt = Date()
}

enum TransactionState: String, Codable, Sendable { case pending = "Pending", applied = "Applied", failed = "Failed", conflict = "Conflict", restored = "Restored" }
struct ConfigurationTransaction: Identifiable, Codable, Sendable {
    var id = UUID()
    var profileID: UUID
    var title: String
    var detail: String
    var state: TransactionState = .pending
    var createdAt = Date()
    var recoveryPath: String?
    var safeToLaunch: Bool? = nil
}
