import SwiftUI

struct SoftwareUpdateSettings: View {
    private var updates: SoftwareUpdateStore { .shared }

    var body: some View {
        Section("Software updates") {
            if updates.isConfigured {
                Toggle("Automatically check for updates", isOn: Binding(get: { updates.automaticChecks }, set: { updates.setAutomaticChecks($0) }))
                HStack {
                    if let date = updates.lastCheck {
                        Text("Last checked \(date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("Signed updates · Install when ready")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Check for Updates…") { updates.checkForUpdates() }
                        .disabled(!updates.canCheckForUpdates)
                }
                if let status = updates.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Automatic updates")
                        Text("Awaiting the first qualified signed release.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link("Releases", destination: URL(string: "https://github.com/Kian-hdr/profile-deck/releases")!)
                }
            }
        }
    }
}
