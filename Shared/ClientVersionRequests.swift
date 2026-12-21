import Foundation
import Darwin

/// The bridge queues lifecycle requests for the running manager, which remains
/// the sole writer of the profile registry. A receipt describes actual progress.
struct ClientVersionRequest: Codable, Identifiable, Sendable, Equatable {
    enum Action: String, Codable, Sendable {
        case create, select, open, quit, probe
        case editProfile, reorderProfile, reorderVersion, activate, removeProfile
        case refresh, updateSettings, refreshBilling, disconnectBilling
        case restart, resetFloatingTabs, setLaunchAtLogin, setAllNativeMenuBarIcons
        case billingStatus, editInUI, showManager, showSwitcher
    }
    var id: UUID
    var callerID: UUID
    var action: Action
    var profileID: UUID?
    var versionID: String?
    var name: String?
    var createdAt: Date
    // Non-secret settings only. Optional for decoding prior request receipts.
    var parameters: [String: String]? = nil

    var fields: [String: String] { parameters ?? [:] }

    func validateFields() throws {
        let allowed: Set<String>
        switch action {
        case .create: allowed = ["color", "automaticSharing", "startAtLogin", "authMode", "adoptExisting", "homePath", "dataPath"]
        case .editProfile: allowed = ["name", "color", "automaticSharing", "startAtLogin", "favorite", "hidden", "tabVisible", "muted", "showMenuUsage", "nativeMenuBarIconVisible"]
        case .reorderProfile: allowed = ["beforeProfileID"]
        case .reorderVersion: allowed = ["beforeVersionID"]
        case .removeProfile: allowed = ["confirmed"]
        case .setLaunchAtLogin, .setAllNativeMenuBarIcons: allowed = ["enabled"]
        case .updateSettings:
            allowed = ["appearance", "namedDockCopies", "highContrastDark", "showFloatingTabs", "completionAlerts", "inputAlerts", "failureAlerts", "usageAlerts", "sound", "warningThreshold", "criticalThreshold", "refreshSeconds", "shortcutKeyCode", "shortcutModifiers"]
        default: allowed = []
        }
        guard Set(fields.keys).isSubset(of: allowed), fields.allSatisfy({ $0.value.utf8.count <= (["homePath", "dataPath"].contains($0.key) ? 4096 : 256) }),
              name.map({ $0.utf8.count <= 400 }) ?? true,
              versionID.map({ $0.utf8.count <= 256 }) ?? true else {
            throw ClientLibraryError(message: "Unsupported manager request parameter.")
        }
        // Only allow bounded values and exact supported tokens for fields that
        // could otherwise be misused to transport a secret into a receipt.
        let booleanKeys: Set<String> = ["automaticSharing", "startAtLogin", "favorite", "hidden", "tabVisible", "muted", "showMenuUsage", "nativeMenuBarIconVisible", "confirmed", "namedDockCopies", "highContrastDark", "showFloatingTabs", "completionAlerts", "inputAlerts", "failureAlerts", "usageAlerts", "sound", "adoptExisting", "enabled"]
        for (key, value) in fields where booleanKeys.contains(key) {
            guard ["true", "false"].contains(value) else { throw ClientLibraryError(message: "Use true or false for boolean manager parameters.") }
        }
        if let auth = fields["authMode"], !["subscription", "apiKey"].contains(auth) {
            throw ClientLibraryError(message: "Unsupported authentication mode.")
        }
        if let color = fields["color"], !["blue", "green", "orange", "purple", "pink", "gray"].contains(color) {
            throw ClientLibraryError(message: "Unsupported profile color.")
        }
        if let appearance = fields["appearance"], !["System", "Light", "Dark"].contains(appearance) {
            throw ClientLibraryError(message: "Unsupported appearance.")
        }
        for key in ["warningThreshold", "criticalThreshold", "refreshSeconds", "shortcutKeyCode", "shortcutModifiers"] {
            if let value = fields[key], Int(value) == nil { throw ClientLibraryError(message: "A numeric manager parameter is invalid.") }
        }
        if let value = fields["beforeProfileID"], UUID(uuidString: value) == nil {
            throw ClientLibraryError(message: "The destination profile ID is invalid.")
        }
        // Free-text naming is supported only for creation or editing. Do not
        // permit unrelated requests to carry arbitrary text.
        if action != .create, name != nil { throw ClientLibraryError(message: "Unexpected request name.") }
        if ![.create, .select, .reorderVersion].contains(action), versionID != nil {
            throw ClientLibraryError(message: "Unexpected version selection.")
        }
    }
}

struct ClientVersionReceipt: Codable, Sendable {
    enum State: String, Codable, Sendable { case pending, running, succeeded, failed }
    var request: ClientVersionRequest
    var state: State
    var detail: String
    var profileID: UUID?
    var updatedAt = Date()
}

struct ClientVersionRequests: Sendable {
    static let notification = Notification.Name("space.exlumina.profiledeck.clientVersionRequests")
    let directory: URL

    init(managerDirectory: URL) {
        directory = managerDirectory.appendingPathComponent("Version Requests", isDirectory: true)
    }

    func enqueue(_ request: ClientVersionRequest) throws -> ClientVersionReceipt {
        try request.validateFields()
        return try locked {
            if let existing = try loadIfPresent(request.id) {
                guard existing.request.callerID == request.callerID,
                      existing.request.action == request.action, existing.request.profileID == request.profileID,
                      existing.request.versionID == request.versionID, existing.request.name == request.name,
                      existing.request.fields == request.fields else {
                    throw ClientLibraryError(message: "This request ID already belongs to another operation.")
                }
                return existing
            }
            let receipt = ClientVersionReceipt(request: request, state: .pending, detail: "Waiting for the running Profile Deck manager.")
            try write(receipt)
            return receipt
        }
    }

    func status(id: UUID, callerID: UUID) throws -> ClientVersionReceipt {
        guard let result = try loadIfPresent(id), result.request.callerID == callerID else {
            throw ClientLibraryError(message: "The request does not exist for this profile.")
        }
        return result
    }

    func claimNext(now: Date = Date()) throws -> ClientVersionRequest? {
        try locked {
            let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            let pending = try urls.filter { $0.pathExtension == "json" }
                .map { try JSONDecoder().decode(ClientVersionReceipt.self, from: Data(contentsOf: $0)) }
                .filter { $0.state == .pending }.sorted { $0.request.createdAt < $1.request.createdAt }
            for var receipt in pending {
                if now.timeIntervalSince(receipt.request.createdAt) > 120 || receipt.request.createdAt > now {
                    receipt.state = .failed; receipt.detail = "The request expired before the manager could start it."; receipt.updatedAt = now
                    try write(receipt)
                    continue
                }
                receipt.state = .running; receipt.detail = "Manager is executing the request."; receipt.updatedAt = now
                try write(receipt)
                return receipt.request
            }
            return nil
        }
    }

    func finish(_ request: ClientVersionRequest, succeeded: Bool, detail: String, profileID: UUID? = nil) throws {
        try locked {
            guard var receipt = try loadIfPresent(request.id), receipt.request == request, receipt.state == .running else {
                throw ClientLibraryError(message: "The operation no longer owns its receipt.")
            }
            receipt.state = succeeded ? .succeeded : .failed
            receipt.detail = String(detail.prefix(4_000)); receipt.profileID = profileID; receipt.updatedAt = Date()
            try write(receipt)
        }
    }

    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }
    private func loadIfPresent(_ id: UUID) throws -> ClientVersionReceipt? {
        let source = url(id)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        return try JSONDecoder().decode(ClientVersionReceipt.self, from: Data(contentsOf: source))
    }
    private func write(_ receipt: ClientVersionReceipt) throws {
        let destination = url(receipt.request.id)
        try JSONEncoder().encode(receipt).write(to: destination, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = Darwin.open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw ClientLibraryError(message: "Unable to open the manager request lock.") }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw ClientLibraryError(message: "The manager is processing a request. Try again.") }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }
}
