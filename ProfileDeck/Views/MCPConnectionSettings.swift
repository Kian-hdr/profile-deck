import AppKit
import SwiftUI

struct MCPConnectionSettings: View {
    var model: AppModel
    @State private var profileID: UUID?
    @State private var format: MCPConnectionConfiguration.Format = .json
    @State private var copied = false
    @State private var showsPreview = false

    private var profiles: [Profile] {
        DeckLogic.manuallyOrdered(model.deck.profiles.filter { $0.localThreadLinksEnabled != false })
    }

    private var selectedProfile: Profile? {
        profiles.first { $0.id == profileID }
            ?? profiles.first { $0.id == model.selectedProfileID }
            ?? profiles.first
    }

    private var profileSelection: Binding<UUID?> {
        Binding(get: { selectedProfile?.id }, set: { profileID = $0 })
    }

    var body: some View {
        Section("MCP connection") {
            LabeledContent("Transport", value: "Local (stdio)")
            if !model.isDemo, let profile = selectedProfile,
               let connection = model.mcpConnectionConfiguration(for: profile.id),
               let configuration = connection.text(format: format) {
                Picker("Agent profile", selection: profileSelection) {
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                Text("Choose the registered profile the local agent will use. MCP also permits management of other enabled profiles, so connect trusted agents only.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("Configuration", selection: $format) {
                    ForEach(MCPConnectionConfiguration.Format.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                HStack {
                    Text(format == .toml
                         ? "Merge into the agent’s Codex config.toml."
                         : "Merge into the agent’s MCP configuration.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        copied = pasteboard.setString(configuration, forType: .string)
                    } label: {
                        Label(copied ? "Copied" : "Copy Configuration", systemImage: copied ? "checkmark" : "document.on.document")
                    }
                }
                DisclosureGroup("Configuration preview", isExpanded: $showsPreview) {
                    ScrollView(.horizontal) {
                        Text(configuration)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(10)
                    }
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                }
                Text("Reconnect the local agent to discover the tools. Profile Deck must be running for management requests.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("A registered profile with the local MCP enabled is required to prepare a connection.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: selectedProfile?.id) { copied = false }
        .onChange(of: format) { copied = false }
    }
}
