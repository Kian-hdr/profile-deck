import AppKit
import SwiftUI

struct MCPConnectionSettings: View {
    var model: AppModel
    @State private var copied = false
    @State private var preview: MCPConfigurationPresentation?

    private var profile: Profile? {
        MCPConnectionConfiguration.defaultProfile(in: model.deck.profiles, sourceHome: model.deck.world.sourceHome)
    }

    var body: some View {
        Section("MCP connection") {
            if let profile,
               let connection = model.mcpConnectionConfiguration(for: profile.id),
               let json = connection.text(format: .json) {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Connect an agent")
                        Text("Local stdio · Trusted agents on this Mac")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button {
                        preview = MCPConfigurationPresentation(profileName: profile.name, connection: connection)
                    } label: {
                        Text("View Configuration…")
                    }
                    .fixedSize()
                    Button {
                        copied = copyMCPConfiguration(json)
                    } label: {
                        Label(copied ? "Copied" : "Copy JSON", systemImage: copied ? "checkmark" : "document.on.document")
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                }
            } else {
                Text("Register a profile with MCP enabled to prepare a local connection.")
                    .foregroundStyle(.secondary)
            }
        }
        .onChange(of: profile?.id) { copied = false }
        .sheet(item: $preview) { presentation in
            MCPConfigurationSheet(presentation: presentation)
        }
    }
}

private struct MCPConfigurationPresentation: Identifiable {
    let id = UUID()
    let profileName: String
    let connection: MCPConnectionConfiguration
}

private struct MCPConfigurationSheet: View {
    let presentation: MCPConfigurationPresentation
    @Environment(\.dismiss) private var dismiss
    @State private var format: MCPConnectionConfiguration.Format = .json
    @State private var copied = false

    private var configuration: String? { presentation.connection.text(format: format) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("MCP Configuration")
                        .font(.title2.weight(.semibold))
                    Text("Local stdio · \(presentation.profileName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Configuration format", selection: $format) {
                    ForEach(MCPConnectionConfiguration.Format.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            Text(format == .toml
                 ? "Merge into the agent’s Codex config.toml, then reconnect."
                 : "Merge into the agent’s MCP settings, then reconnect.")
                .foregroundStyle(.secondary)
                .font(.callout)

            ScrollView(.vertical) {
                Text(configuration ?? "Configuration unavailable.")
                    .font(.system(.body, design: .monospaced))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(height: 300)
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))

            Text("Connect trusted agents only. Profile Deck must be running for management requests.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Spacer()
                Button {
                    if let configuration { copied = copyMCPConfiguration(configuration) }
                } label: {
                    Label(copied ? "Copied" : "Copy Configuration", systemImage: copied ? "checkmark" : "document.on.document")
                }
                .disabled(configuration == nil)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640)
        .onChange(of: format) { copied = false }
    }
}

private func copyMCPConfiguration(_ text: String) -> Bool {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    return pasteboard.setString(text, forType: .string)
}
