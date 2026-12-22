import Foundation
import AppKit

extension AppModel {
    func saveHandoff(_ handoff: Handoff) { var h = handoff; h.updatedAt = Date(); if let i = deck.handoffs.firstIndex(where: { $0.id == h.id }) { deck.handoffs[i] = h } else { deck.handoffs.append(h) }; persist() }
    func removeHandoff(_ id: UUID) { if let handoff = deck.handoffs.first(where: { $0.id == id }) { deck.archivedHandoffs.append(handoff) }; deck.handoffs.removeAll { $0.id == id }; persist() }
    func restoreHandoff(_ id: UUID) { if let handoff = deck.archivedHandoffs.first(where: { $0.id == id }) { deck.archivedHandoffs.removeAll { $0.id == id }; saveHandoff(handoff) } }
    func copyAndOpen(_ handoff: Handoff) {
        guard handoff.ownershipReleased, !handoff.objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let profile = deck.profiles.first(where: { $0.id == handoff.destinationProfileID }),
              FileManager.default.fileExists(atPath: handoff.workspacePath) else { errorMessage = "Choose an available workspace and destination, enter the objective, and release source ownership before continuing."; return }
        guard handoff.canTransferSourceContext else {
            errorMessage = "A private or unsupported conversation link cannot transfer to another profile. Replace it with a ChatGPT shared-conversation link, or capture the context in the reviewed brief."
            return
        }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(handoff.rendered, forType: .string)
        var copied = handoff; copied.state = .ready; saveHandoff(copied)
        open(profile)
        record("Handoffs", "Copied reviewed handoff. It was not submitted to the destination.")
    }
    func acknowledgeHandoff(_ id: UUID) { if let i = deck.handoffs.firstIndex(where: { $0.id == id }) { deck.handoffs[i].state = .acknowledged; persist() } }
    func markRead(_ task: TaskObservation) { if let i = deck.tasks.firstIndex(where: { $0.id == task.id && $0.profileID == task.profileID }) { deck.tasks[i].unread = false; persist() } }
}
