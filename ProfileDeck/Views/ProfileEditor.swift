import SwiftUI

struct ProfileEditor: View {
    var model: AppModel
    var existing: Profile?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var accent: ProfileAccent = .blue
    @State private var home = ""
    @State private var data = ""
    @State private var adopting = false
    @State private var automaticSharing = true
    @State private var billingSourceID = ""
    @State private var billingSources: [BillingSource] = []
    @State private var busy = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "Add Profile" : "Edit Profile")
                .font(.headline)
            TextField("Nickname", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .accessibilityLabel("Nickname")
            LabeledContent("Profile color") {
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
            Toggle("Automatically connect shared resources", isOn: $automaticSharing)
                .help("Connect shared skills and eligible integrations to this profile.")
            if existing == nil {
                Picker("Profile folders", selection: $adopting) {
                    Text("Automatic").tag(false)
                    Text("Choose existing folders…").tag(true)
                }
                if adopting {
                    PathPicker(title: "Profile home", path: $home)
                    PathPicker(title: "Application data", path: $data)
                }
            }
            if let existing, (existing.verifiedAuthMode ?? existing.authMode) == .apiKey {
                Picker("Spending source", selection: $billingSourceID) {
                    Text("Not linked").tag("")
                    ForEach(billingSources) { Text($0.name).tag($0.id) }
                    if !billingSourceID.isEmpty && !billingSources.contains(where: { $0.id == billingSourceID }) {
                        Text("Saved source unavailable").tag(billingSourceID)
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
        .frame(width: 390)
        .disabled(busy)
        .interactiveDismissDisabled(busy)
        .onAppear {
            name = existing?.name ?? ""
            billingSourceID = existing?.billingSourceID ?? ""
            automaticSharing = existing?.automaticallySharesResources ?? true
            if let existing {
                accent = ProfileAccent(rawValue: existing.color) ?? .blue
            } else {
                let used = Set(model.deck.profiles.map(\.color))
                accent = ProfileAccent.allCases.first { !used.contains($0.rawValue) } ?? .blue
            }
            nameFocused = true
        }
        .task {
            guard let existing, (existing.verifiedAuthMode ?? existing.authMode) == .apiKey else { return }
            billingSources = (try? await model.billingSources()) ?? []
        }
    }

    private var buttonTitle: String {
        if existing != nil { return "Save" }
        return adopting ? "Add Profile" : "Create and Open"
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!adopting || (home.hasPrefix("/") && data.hasPrefix("/") && home != data))
    }

    private func save() {
        guard valid, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                if let existing {
                    guard var profile = model.deck.profiles.first(where: { $0.id == existing.id }) else {
                        throw DeckError.message("This profile was removed while its editor was open.")
                    }
                    profile.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    profile.color = accent.rawValue
                    profile.automaticSharing = automaticSharing
                    model.update(profile)
                    let sourceID = billingSourceID.isEmpty ? nil : billingSourceID
                    if sourceID != profile.billingSourceID {
                        model.setBillingSource(sourceID, for: profile.id)
                    }
                    dismiss()
                } else {
                    let profile = try await model.addProfile(name: name, authMode: .subscription,
                        homePath: adopting ? home : "", dataPath: adopting ? data : "", adoptExisting: adopting,
                        color: accent.rawValue, automaticSharing: automaticSharing)
                    dismiss()
                    if profile.createdByDeck { model.open(profile) }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
