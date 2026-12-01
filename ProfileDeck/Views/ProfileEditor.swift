import SwiftUI

struct ProfileEditor: View {
    var model: AppModel
    var existing: Profile?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var home = ""
    @State private var data = ""
    @State private var adopting = false
    @State private var busy = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(existing == nil ? "Add Profile" : "Rename Profile")
                .font(.headline)
            TextField("Profile name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .accessibilityLabel("Profile name")
            if existing == nil {
                Toggle("Use existing profile folders", isOn: $adopting)
                if adopting {
                    PathPicker(title: "Profile home", path: $home)
                    PathPicker(title: "Application data", path: $data)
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
            nameFocused = true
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
                    model.update(profile)
                    dismiss()
                } else {
                    let profile = try await model.addProfile(name: name, authMode: .subscription,
                        homePath: adopting ? home : "", dataPath: adopting ? data : "", adoptExisting: adopting)
                    dismiss()
                    if profile.createdByDeck { model.open(profile) }
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
