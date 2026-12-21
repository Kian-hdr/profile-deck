import Foundation
import Darwin

/// Explicit, dated observation of the organization wallet on the official
/// dashboard. The format, path and profile identity are independent of old
/// application caches. This store never authenticates or estimates credits.
struct OpenAIBillingObservationStore: Sendable {
    private let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Profile Deck/OpenAI Billing Observations", isDirectory: true)
    }

    private func url(profileID: UUID) -> URL {
        directory.appendingPathComponent(profileID.uuidString.lowercased() + ".json")
    }

    func read(profileID: UUID, sourceName: String, now: Date = Date()) -> DashboardBillingReading? {
        let observationURL = url(profileID: profileID)
        let descriptor = Darwin.open(observationURL.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_size > 0, info.st_size <= 4096,
              let data = try? file.read(upToCount: 4097), data.count <= 4096,
              let reading = try? JSONDecoder().decode(DashboardBillingReading.self, from: data),
              Self.valid(reading, profileID: profileID, sourceName: sourceName, now: now),
              APISpendSnapshot.isCurrentObservation(reading.observedAt, at: now) else { return nil }
        return reading
    }

    /// Only called with the user's authorized, directly observed dashboard
    /// values and the exact profile that they describe. Never copy other data.
    func record(profileID: UUID, sourceName: String, organization: String,
                observedAt: Date, creditUSD: Double, monthSpendUSD: Double,
                now: Date = Date()) throws {
        let reading = DashboardBillingReading(sourceID: OpenAIOrganizationBilling.sourceID(profileID: profileID),
            sourceName: sourceName, organization: organization, observedUnixSeconds: observedAt.timeIntervalSince1970,
            creditUSD: creditUSD, monthSpendUSD: monthSpendUSD)
        guard Self.valid(reading, profileID: profileID, sourceName: sourceName, now: now),
              APISpendSnapshot.isCurrentObservation(observedAt, at: now) else {
            throw DeckError.message("Supply a current official billing dashboard observation for this profile.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                               attributes: [.posixPermissions: 0o700])
        let lockURL = directory.appendingPathComponent(".write-lock")
        let descriptor = Darwin.open(lockURL.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw DeckError.message("Unable to open the private billing observation store.") }
        defer { Darwin.close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw DeckError.message("Billing observation is being updated. Try again.") }
        defer { flock(descriptor, LOCK_UN) }
        if let old = read(profileID: profileID, sourceName: sourceName, now: now), old.observedAt >= observedAt {
            throw DeckError.message("A newer or identical billing observation is already saved.")
        }
        let staging = directory.appendingPathComponent(".\(UUID().uuidString.lowercased()).json")
        defer { try? FileManager.default.removeItem(at: staging) }
        let data = try JSONEncoder().encode(reading)
        guard FileManager.default.createFile(atPath: staging.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw DeckError.message("Unable to write the private billing observation.")
        }
        // A same-directory rename is atomic and never follows a destination symlink.
        guard Darwin.rename(staging.path, url(profileID: profileID).path) == 0 else {
            throw DeckError.message("Unable to save the private billing observation.")
        }
    }

    private static func valid(_ reading: DashboardBillingReading, profileID: UUID, sourceName: String, now: Date) -> Bool {
        reading.sourceID == OpenAIOrganizationBilling.sourceID(profileID: profileID) &&
        reading.sourceName == sourceName && !sourceName.isEmpty && sourceName.utf8.count <= 256 &&
        !reading.organization.isEmpty && reading.organization.utf8.count <= 256 &&
        !reading.organization.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) &&
        reading.observedUnixSeconds.isFinite && reading.observedUnixSeconds >= 0 && reading.observedAt <= now &&
        reading.creditUSD.isFinite && abs(reading.creditUSD) <= 1e12 &&
        reading.monthSpendUSD.isFinite && abs(reading.monthSpendUSD) <= 1e12
    }
}
