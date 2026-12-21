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
                    Text("Shared resources")
                    Toggle("Connect automatically", isOn: $automaticSharing)
                        .help("Connect shared skills and eligible integrations to this profile.")
                        .frame(maxWidth: .infinity, alignment: .leading)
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
        .onAppear {
            let initial = existing.map { model.selectedVersionText(for: $0) } ?? model.clientBuilds.first(where: { $0.id == preferredVersionID })?.version ?? "Latest"
            versionText = initial; initialVersionText = model.resolveVersionChoice(initial) ?? initial
            name = existing?.name ?? ""
            automaticSharing = existing?.automaticallySharesResources ?? (initial == "Latest")
            if let existing {
                accent = ProfileAccent(rawValue: existing.color) ?? .blue
            } else {
                let used = Set(model.deck.profiles.map(\.color))
                accent = ProfileAccent.allCases.first { !used.contains($0.rawValue) } ?? .blue
            }
            nameFocused = true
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
