import Foundation

enum TaskState: String, Codable, CaseIterable, Sendable { case running = "Running", input = "Needs input", completed = "Completed", failed = "Failed", interrupted = "Interrupted", unavailable = "Unavailable" }

struct TaskObservation: Identifiable, Codable, Sendable {
    var id: String
    var profileID: UUID
    var turnID: String
    var title: String
    var state: TaskState
    var unread = false
    var observedAt = Date()
}

enum HandoffState: String, Codable, CaseIterable, Sendable { case draft = "Draft", ready = "Ready", submitted = "Submitted", unconfirmed = "Delivery unconfirmed", acknowledged = "Acknowledged" }
enum HandoffContextLinkKind: String, Codable, CaseIterable, Sendable {
    case none
    case sharedConversation
    case privateThread
    case unsupported

    static func classify(_ value: String?) -> Self {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return .none }
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased() else { return .unsupported }
        let host = components.host?.lowercased()
        let path = components.path.lowercased()
        if scheme == "https", host == "chatgpt.com", path.hasPrefix("/share/") { return .sharedConversation }
        if scheme == "codex" || scheme == "chatgpt" || (scheme == "https" && host == "chatgpt.com" && path.hasPrefix("/c/")) { return .privateThread }
        return .unsupported
    }

    var isTransferable: Bool { self == .none || self == .sharedConversation }

    var editorDetail: String {
        switch self {
        case .none:
            "Optional. Add a reviewed ChatGPT shared-conversation link when chat-only context must accompany this brief."
        case .sharedConversation:
            "This shared conversation snapshot will be included in the copied continuation brief. The destination still starts its own private conversation."
        case .privateThread:
            "Private thread deep links are scoped to the source profile and cannot be transferred. Create a ChatGPT shared-conversation link in the source profile instead."
        case .unsupported:
            "Use a ChatGPT shared-conversation link beginning with https://chatgpt.com/share/, or leave this blank and capture the necessary context in the brief."
        }
    }
}
struct Handoff: Identifiable, Codable, Sendable {
    var id = UUID()
    var title = "New handoff"
    var sourceProfileID: UUID?
    var destinationProfileID: UUID?
    var workspacePath = ""
    var objective = ""
    var progress = ""
    var filesAndChecks = ""
    var nextSteps = ""
    var pendingApprovals = ""
    var backgroundJobs = ""
    /// A user-approved snapshot URL only. Profile Deck never fetches or reads it.
    var sourceContextLink: String? = nil
    var ownershipReleased = false
    var state: HandoffState = .draft
    var updatedAt = Date()
    var sourceContextKind: HandoffContextLinkKind { HandoffContextLinkKind.classify(sourceContextLink) }
    var canTransferSourceContext: Bool { sourceContextKind.isTransferable }
    var rendered: String {
        let context: String
        switch sourceContextKind {
        case .none:
            context = "No shared conversation was attached. Treat this reviewed brief as the complete transferred context."
        case .sharedConversation:
            context = "Read this user-approved shared conversation snapshot before continuing:\n\(sourceContextLink!.trimmingCharacters(in: .whitespacesAndNewlines))\n\nIt provides reference context only. Continue in a separate destination conversation and verify workspace state before editing."
        case .privateThread:
            context = "A private source-thread link was supplied but deliberately omitted. It is scoped to the source profile. Ask for a ChatGPT shared-conversation link or capture the missing context in this brief."
        case .unsupported:
            context = "The supplied source link is not a transferable ChatGPT shared-conversation link and was deliberately omitted. Capture the relevant context in this brief."
        }
        return "# \(title)\n\n## Objective\n\(objective)\n\n## Source conversation context\n\(context)\n\n## Verified progress\n\(progress)\n\n## Workspace\n\(workspacePath)\n\n## Files and checks\n\(filesAndChecks)\n\n## Next steps and unresolved decisions\n\(nextSteps)\n\n## Pending approvals\n\(pendingApprovals)\n\n## Background jobs\n\(backgroundJobs)\n\n## Ownership\n\(ownershipReleased ? "Source ownership explicitly released for this handoff." : "Ownership has not been released. Do not begin overlapping edits.")\n"
    }
}
