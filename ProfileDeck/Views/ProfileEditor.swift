import SwiftUI

struct ProfileEditor: View {
    var model: AppModel
    var existing: Profile?
    var preferredVersionID: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accent: ProfileAccent = .blue
    @State private var home = ""
    @State private var data = ""
    @State private var adopting = false
    @State private var automaticSharing = true
    @State private var versionText = "Latest"
    @State private var initialVersionText = "Latest"
    @State private var busy = false
    @State private var error: String?
    @State private var billingKey = ""
    @State private var billingError: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "Add Profile" : "Edit Profile")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 13) {
                GridRow {
                    Text("Nickname")
                    TextField("", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .focused($nameFocused)
                        .accessibilityLabel("Nickname")
                        .frame(maxWidth: .infinity)
                }
                GridRow {
                    Text("Profile color")
                    colorPicker
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GridRow(alignment: .top) {
                    Text("Version").padding(.top, 4)
                    versionPicker
                }
                GridRow {
                    Text("Synchronization")
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle("Sync automatically", isOn: $automaticSharing)
                            .help("Synchronize projects, appearance, portable preferences, skills and eligible integrations when the profile is closed.")
                        if automaticSharing, let existing, let status = model.portableSyncStatus[existing.id] {
                            Text(status).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let profile = billingProfile {
                    GridRow(alignment: .top) {
                        Text("OpenAI billing").padding(.top, 4)
                        billingControls(for: profile)
                    }
                }
                if existing == nil {
                    GridRow {
                        Text("Profile folders")
                        ProfileFolderPicker(adopting: $adopting)
                            .frame(height: 26)
                            .frame(maxWidth: .infinity)
                    }
                    if adopting {
                        GridRow {
                            Text("Profile home")
                            PathPicker(title: "Profile home", path: $home)
                        }
                        GridRow {
                            Text("Application data")
                            PathPicker(title: "Application data", path: $data)
                        }
                    }
                }
            }
            if let error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(buttonTitle, action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!valid)
            }
        }
        .padding(20)
        .frame(width: 440)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .task { await model.refreshVersionSuggestions() }
        .onDisappear { billingKey = "" }
        .onAppear {
            let initial = existing.map { model.selectedVersionText(for: $0) } ?? model.clientBuilds.first(where: { $0.id == preferredVersionID })?.version ?? "Latest"
            versionText = initial; initialVersionText = model.resolveVersionChoice(initial) ?? initial
            name = existing?.name ?? ""
            automaticSharing = existing?.automaticallySharesResources ?? true
            if let existing {
                accent = ProfileAccent(rawValue: existing.color) ?? .blue
            } else {
                let used = Set(model.deck.profiles.map(\.color))
                accent = ProfileAccent.allCases.first { !used.contains($0.rawValue) } ?? .blue
            }
            nameFocused = true
        }

    }

    private var billingProfile: Profile? {
        guard let id = existing?.id,
              let profile = model.deck.profiles.first(where: { $0.id == id }),
              profile.authMode == .apiKey || profile.verifiedAuthMode == .apiKey || model.hasOpenAIBilling(profileID: id) else {
            return nil
        }
        return profile
    }

    private func billingControls(for profile: Profile) -> some View {
        let connected = model.hasOpenAIBilling(profileID: profile.id)
        return VStack(alignment: .leading, spacing: 6) {
            if connected {
                HStack {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer(minLength: 4)
                    Button("Disconnect", role: .destructive) { disconnectBilling(profile.id) }
                        .controlSize(.small)
                }
            } else {
                HStack(spacing: 8) {
                    SecureField("Admin key", text: $billingKey)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("OpenAI organization admin key")
                    Button("Connect") { connectBilling(profile.id) }
                        .disabled(billingKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            Text("Read organization costs without changing Codex sign-in.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let billingError {
                Text(billingError)
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connectBilling(_ profileID: UUID) {
        guard !busy else { return }
        let key = billingKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        billingKey = ""
        billingError = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.connectOpenAIBilling(profileID: profileID, key: key)
            } catch {
                // Do not display transport diagnostics alongside a secret-entry field.
                billingError = "Could not connect. Verify the organization admin key and try again."
            }
        }
    }

    private func disconnectBilling(_ profileID: UUID) {
        guard !busy else { return }
        billingError = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await model.disconnectOpenAIBilling(profileID: profileID)
            } catch {
                billingError = "Could not disconnect billing. Try again."
            }
        }
    }

    private var colorPicker: some View {
        HStack(spacing: 8) {
            ForEach(ProfileAccent.allCases, id: \.self) { option in
                Button { accent = option } label: {
                    ZStack {
                        Circle().fill(option.color).frame(width: 20, height: 20)
                        if accent == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.black)
                        }
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                    .overlay {
                        if accent == option {
                            Circle().strokeBorder(.primary.opacity(0.65), lineWidth: 1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(option.rawValue.capitalized)
                .accessibilityLabel(option.rawValue.capitalized)
                .accessibilityAddTraits(accent == option ? .isSelected : [])
            }
        }
    }

    private var versionPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            VersionComboBox(text: $versionText, versions: model.versionOptionLabels)
                .frame(height: 26)
                .frame(maxWidth: .infinity)
            if versionText.range(of: #"^[0-9.]+$"#, options: .regularExpression) != nil, !model.availableClientVersions.contains(versionText),
               let offered = ClientVersionLibrary.suggestions(model.availableClientVersions, query: versionText).first,
               offered != versionText {
                Button("Suggested: \(offered)") { versionText = offered }
                    .buttonStyle(.plain).foregroundStyle(.tint).font(.caption)
            }
            if let selected = model.resolveVersionChoice(versionText), let build = model.clientBuilds.first(where: { $0.version == selected }) {
                Label(build.qualification.rawValue, systemImage: build.qualification.symbol)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if existing != nil && model.resolveVersionChoice(versionText) != initialVersionText {
                Text("Applies after normal close, with a recovery copy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var buttonTitle: String {
        if existing != nil { return "Save" }
        return adopting ? "Add Profile" : "Create and Open"
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && model.resolveVersionChoice(versionText) != nil
            && (!adopting || (home.hasPrefix("/") && data.hasPrefix("/") && home != data && model.resolveVersionChoice(versionText) == "Latest"))
    }

    private func save() {
        guard valid, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                guard let choice = model.resolveVersionChoice(versionText) else { throw DeckError.message("Choose a release version.") }
                if let existing {
                    if choice != initialVersionText {
                        let selected = try await model.prepareVersionChoice(choice)
                        try await model.selectVersion(for: existing.id, retainedID: selected)
                    }
                    guard var profile = model.deck.profiles.first(where: { $0.id == existing.id }) else {
                        throw DeckError.message("This profile was removed while its editor was open.")
                    }
                    profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.color = accent.rawValue
                    profile.automaticSharing = automaticSharing
                    model.update(profile)
                    dismiss()
                } else {
                    let selected = try await model.prepareVersionChoice(choice)
                    let profile = try await model.addProfile(name: name, authMode: .subscription,
                        homePath: adopting ? home : "", dataPath: adopting ? data : "", adoptExisting: adopting,
                        color: accent.rawValue, automaticSharing: automaticSharing, clientVersionID: selected)
                    dismiss()
                    if profile.createdByDeck { model.open(profile) }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
