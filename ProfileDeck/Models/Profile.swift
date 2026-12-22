import Foundation

enum AuthMode: String, Codable, CaseIterable, Sendable { case subscription = "ChatGPT", apiKey = "API key" }
enum ProcessState: String, Codable, Sendable {
    case closed = "Closed", launching = "Opening", open = "Open", closing = "Closing…"
    case unknown = "Unknown", unresponsive = "Not responding"

    var isTransitioning: Bool { self == .launching || self == .closing }
}

enum ProfileOrder: String, Codable, CaseIterable, Sendable { case manual = "Manual order", attention = "Attention first", recent = "Recently active", allowance = "Available allowance" }

struct Profile: Identifiable, Codable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var color = "blue"
    var authMode: AuthMode = .subscription
    var homePath: String
    var dataPath: String
    var appPath = "/Applications/ChatGPT.app"
    var clientVersionID: String?
    // A deferred version selection does not change the executable of a running profile.
    var pendingClientVersion: String?
    var favorite = false
    var hidden = false
    var tabVisible = true
    var manualOrder = 0
    var lastFocused: Date?
    var observedAccount: String?
    var verifiedAuthMode: AuthMode?
    var identityCheckedAt: Date?
    var billingSourceID: String?
    var showMenuUsage: Bool?
    var hiddenMenuUsageWindowIDs: Set<String>?
    // Nil leaves the native client's own default untouched.
    var nativeMenuBarIconVisible: Bool?
    // Opt-in to the local read-only MCP bridge. Existing registrations are
    // enabled by the 0.2.6 migration because their owner requested it.
    var localThreadLinksEnabled: Bool?
    var localThreadBridgePath: String?
    var automaticSharing: Bool?
    var automaticallySharesResources: Bool { automaticSharing ?? true }
    var showsMenuUsage: Bool { showMenuUsage ?? true }
    func menuWindows(from snapshot: UsageSnapshot?) -> [UsageWindow] {
        guard showsMenuUsage else { return [] }
        return (snapshot?.displayWindows ?? []).filter { !(hiddenMenuUsageWindowIDs ?? []).contains($0.id) }
    }
    func hasMenuUsagePreview(for snapshot: UsageSnapshot?) -> Bool {
        showsMenuUsage && ((snapshot?.displayWindows.isEmpty ?? true) || !menuWindows(from: snapshot).isEmpty)
    }
    var createdByDeck = false
    var startAtLogin = false
    var muted = false
    var snoozedUntil: Date?
    var createdAt = Date()
    var canonicalHome: String { URL(fileURLWithPath: homePath).standardizedFileURL.resolvingSymlinksInPath().path }
    var canonicalData: String { URL(fileURLWithPath: dataPath).standardizedFileURL.resolvingSymlinksInPath().path }
}
struct Capability: Identifiable, Codable, Sendable {
    var id: String
    var available: Bool
    var detail: String
    var checkedAt = Date()
}
struct NativeWindow: Identifiable, Codable, Equatable, Sendable { var id: Int; var title: String }
struct RuntimeSnapshot: Codable, Sendable {
    var profileID: UUID
    var state: ProcessState = .unknown
    var pid: Int32?
    var processStart: String?
    var appVersion: String?
    var clientVersionMatches: Bool?
    var windows: [NativeWindow] = []
    var capabilities: [Capability] = []
    var checkedAt = Date()
    var detail = "Not checked"

    func hasSameDisplayState(as other: Self) -> Bool {
        profileID == other.profileID && state == other.state && pid == other.pid
            && processStart == other.processStart && appVersion == other.appVersion && clientVersionMatches == other.clientVersionMatches
            && windows == other.windows && detail == other.detail
            && capabilities.count == other.capabilities.count
            && zip(capabilities, other.capabilities).allSatisfy {
                $0.id == $1.id && $0.available == $1.available && $0.detail == $1.detail
            }
    }
}
