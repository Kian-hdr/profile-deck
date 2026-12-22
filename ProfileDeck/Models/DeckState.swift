import Foundation

enum AppSection: String, CaseIterable, Codable, Sendable {
    case profiles = "Profiles", versions = "Versions", activity = "Activity", world = "Shared World", integrations = "Integrations", handoffs = "Handoffs", diagnostics = "Diagnostics", settings = "Settings"
    var symbol: String { switch self { case .profiles: "person.crop.rectangle.stack"; case .versions: "square.stack.3d.up"; case .activity: "waveform.path"; case .world: "globe"; case .integrations: "puzzlepiece.extension"; case .handoffs: "arrow.right.arrow.left"; case .diagnostics: "stethoscope"; case .settings: "gearshape" } }
}

struct DiagnosticEvent: Identifiable, Codable, Sendable { var id = UUID(); var date = Date(); var category: String; var message: String }

struct DeckSettings: Codable, Sendable {
    var appearance = "System"
    // Missing on older installations: launch the installed client without a copy.
    var namedDockCopies: Bool?
    var usesNamedDockCopies: Bool { namedDockCopies == true }
    // Legacy storage key retained so existing opt-in becomes the floating-tabs choice.
    var highContrastDark: Bool?
    var usesHighContrastTabs: Bool { highContrastDark == true }
    // Existing manager call sites stay on native appearance while the scoped
    // styling helpers are retired independently of this preference migration.
    var usesHighContrastDark: Bool { false }
    var showFloatingTabs = false
    var notificationsEnabled = false
    var completionAlerts = true
    var inputAlerts = true
    var failureAlerts = true
    var usageAlerts = true
    var sound = false
    var launchAtLogin = true
    // Optional for decoding installations created before default-on startup.
    var launchAtLoginInitialized: Bool?
    var shortcutKeyCode: UInt32 = 49
    var shortcutModifiers: UInt32 = 6144
    var warningThreshold = 80
    var criticalThreshold = 95
    var refreshSeconds = 60
}
struct PersistedDeck: Codable, Sendable {
    var schemaVersion = 1
    var profiles: [Profile] = []
    var lastSelectedProfileID: UUID?
    var world = SharedWorld.initial
    var settings = DeckSettings()
    var integrations: [IntegrationStatus] = []
    var handoffs: [Handoff] = []
    var archivedHandoffs: [Handoff] = []
    var transactions: [ConfigurationTransaction] = []
    var tasks: [TaskObservation] = []
    var usage: [UsageSnapshot] = []
    var notifications: Set<String> = []
    var diagnostics: [DiagnosticEvent] = []
    var onboardingComplete = false
}
enum DeckError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let message) = self { return message }; return nil }
}
