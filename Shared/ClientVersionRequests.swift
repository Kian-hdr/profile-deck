import Foundation
import Darwin

/// The bridge queues lifecycle requests for the running manager, which remains
/// the sole writer of the profile registry. A receipt describes actual progress.
struct ClientVersionRequest: Codable, Identifiable, Sendable, Equatable {
    enum Action: String, Codable, Sendable { case create, select, open, quit, probe }
    var id: UUID
    var callerID: UUID
    var action: Action
    var profileID: UUID?
    var versionID: String?
    var name: String?
    var createdAt: Date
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
        try locked {
            if let existing = try loadIfPresent(request.id) {
                guard existing.request.callerID == request.callerID,
                      existing.request.action == request.action, existing.request.profileID == request.profileID,
                      existing.request.versionID == request.versionID, existing.request.name == request.name else {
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
        try JSONEncoder().encode(receipt).write(to: url(receipt.request.id), options: .atomic)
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
