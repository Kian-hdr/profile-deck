import AppKit
import SwiftUI

struct MCPConnectionSettings: View {
    var model: AppModel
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
                    MCPConfigurationCopyButton(title: "Copy JSON", configuration: json)
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                }
            } else {
                Text("Register a profile with MCP enabled to prepare a local connection.")
                    .foregroundStyle(.secondary)
            }
        }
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
                MCPConfigurationCopyButton(title: "Copy Configuration", configuration: configuration ?? "")
                    .disabled(configuration == nil)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 640)
    }
}

private struct MCPConfigurationCopyButton: View {
    let title: String
    let configuration: String
    @State private var feedbackID: UUID?

    var body: some View {
        Button {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            feedbackID = pasteboard.setString(configuration, forType: .string) ? UUID() : nil
        } label: {
            ZStack {
                Label(title, systemImage: "document.on.document")
                    .opacity(feedbackID == nil ? 1 : 0)
                if feedbackID != nil {
                    Label("Copied", systemImage: "checkmark")
                }
            }
        }
        .accessibilityLabel(feedbackID == nil ? title : "Copied")
        .task(id: feedbackID) {
            guard let feedbackID else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, self.feedbackID == feedbackID else { return }
            self.feedbackID = nil
        }
        .onChange(of: configuration) { feedbackID = nil }
    }
}
