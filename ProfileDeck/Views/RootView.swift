import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @State private var addingProfile = false
    @State private var editingProfile: Profile?
    @State private var removingProfile: Profile?
    @State private var quittingProfile: Profile?

    private var profiles: [Profile] {
        DeckLogic.sorted(model.deck.profiles, query: "", order: .manual,
                         showHidden: true, tasks: [], usage: [])
    }

    var body: some View {
        Group {
            if model.section == .settings {
                DeckSettingsView(model: model)
            } else {
                content
            }
        }
        .navigationTitle("Profile Deck")
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $model.section) {
                    Text("Profiles").tag(AppSection.profiles)
                    Text("Settings").tag(AppSection.settings)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 196)
            }
            ToolbarItem(placement: .primaryAction) {
                if model.section != .settings {
                    Button { addingProfile = true } label: {
                        Label("Add Profile", systemImage: "plus")
                    }
                    .help("Add Profile")
                    .keyboardShortcut("n")
                    .disabled(!model.storageAvailable || model.isLoading)
                }
            }
        }
            .sheet(isPresented: $addingProfile) { ProfileEditor(model: model) }
            .sheet(item: $editingProfile) { ProfileEditor(model: model, existing: $0) }
            .alert("Remove registration?", isPresented: confirmation($removingProfile),
                   presenting: removingProfile) { profile in
                Button("Remove Registration", role: .destructive) { model.remove(profile) }
                Button("Cancel", role: .cancel) {}
            } message: { profile in
                Text("Remove \(profile.name) from Profile Deck. Its account files and history will stay on this Mac.")
            }
            .alert("Quit profile?", isPresented: confirmation($quittingProfile),
                   presenting: quittingProfile) { profile in
                Button("Quit Profile", role: .destructive) { model.requestQuit(profile) }
                Button("Cancel", role: .cancel) {}
            } message: { profile in
                Text("Quit the native app for \(profile.name).")
            }
            .alert("Unable to finish", isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            )) {
                if model.errorOffersAccessibility {
                    Button("Open Accessibility Settings…") { model.openAccessibilitySettings() }
                }
                Button("OK") { model.errorMessage = nil }
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    @ViewBuilder private var content: some View {
        if !model.storageAvailable {
            ContentUnavailableView("Profile storage unavailable", systemImage: "externaldrive.badge.exclamationmark",
                                   description: Text(model.storageFailure ?? "Reopen Profile Deck to retry."))
        } else if !profiles.isEmpty {
            List(selection: $model.selectedProfileID) {
                ForEach(profiles) { profile in
                    profileCard(profile)
                        .tag(profile.id)
                        .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .contextMenu { profileActions(profile) }
                }
            }
            .listStyle(.plain)
            .contentMargins(.vertical, 7, for: .scrollContent)
            .accessibilityLabel("Profiles")
            .onKeyPress(.return) {
                guard let profile = model.selectedProfile else { return .ignored }
                activate(profile)
                return .handled
            }
        } else if model.isLoading || !model.registryLoaded {
            ProgressView("Loading profiles…")
        } else {
            ContentUnavailableView {
                Label("No Profiles", systemImage: "person.crop.rectangle.stack")
            } actions: {
                Button("Add Profile") { addingProfile = true }
            }
        }
    }

    private func profileCard(_ profile: Profile) -> some View {
        let snapshot = model.deck.usage.first { $0.profileID == profile.id }
        let running = model.runtime[profile.id]?.state == .open
        let opening = model.opening.contains(profile.id)
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Button { activate(profile) } label: {
                    HStack(spacing: 11) {
                        ProfileGlyph(profile: profile)
                            .font(.system(size: 24))
                            .frame(width: 42, height: 42)
                            .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(profile.name).font(.headline).lineLimit(1)
                            Text(status(for: profile))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(profile.name)")
                .accessibilityValue(status(for: profile))
                .disabled(opening)

                Button("Edit") { editingProfile = profile }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Edit \(profile.name)")
                if running {
                    Button("Quit…") { quittingProfile = profile }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Quit \(profile.name)")
                }
                Button(opening ? "Opening…" : running ? "Switch" : "Open") { activate(profile) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel(running ? "Switch to \(profile.name)" : "Open \(profile.name)")
                    .disabled(opening)
                Menu { profileActions(profile) } label: {
                    Label("Actions for \(profile.name)", systemImage: "ellipsis.circle")
                        .labelStyle(.iconOnly)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Reorder or remove \(profile.name)")
            }
            ManagerUsageView(profile: profile, snapshot: snapshot)
        }
        .padding(14)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 13))
        .overlay {
            RoundedRectangle(cornerRadius: 13)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private func activate(_ profile: Profile) {
        model.selectedProfileID = profile.id
        model.open(profile)
    }

    @ViewBuilder private func profileActions(_ profile: Profile) -> some View {
        Button("Move Up") { model.order = .manual; model.move(profile, offset: -1) }
            .disabled(profiles.first?.id == profile.id)
        Button("Move Down") { model.order = .manual; model.move(profile, offset: 1) }
            .disabled(profiles.last?.id == profile.id)
        Divider()
        Button("Remove Registration…", role: .destructive) { removingProfile = profile }
    }

    private func status(for profile: Profile) -> String {
        if model.opening.contains(profile.id) { return ProcessState.launching.rawValue }
        return model.runtime[profile.id]?.state.rawValue ?? "Checking"
    }

    private func confirmation(_ profile: Binding<Profile?>) -> Binding<Bool> {
        Binding(get: { profile.wrappedValue != nil },
                set: { if !$0 { profile.wrappedValue = nil } })
    }
}
