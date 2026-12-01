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
        TabView(selection: $model.section) {
            Tab("Profiles", systemImage: "person.crop.rectangle.stack", value: AppSection.profiles) {
                content
            }
            Tab("Settings", systemImage: "gear", value: AppSection.settings) {
                DeckSettingsView(model: model)
            }
        }
        .navigationTitle("Profile Deck")
        .toolbar {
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
            List {
                ForEach(profiles) { profile in
                    profileRow(profile)
                        .contextMenu {
                            Button("Remove Registration…", role: .destructive) {
                                removingProfile = profile
                            }
                        }
                }
                .onMove(perform: reorder)
            }
            .listStyle(.inset)
            .accessibilityLabel("Profiles")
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

    private func profileRow(_ profile: Profile) -> some View {
        let snapshot = model.deck.usage.first { $0.profileID == profile.id }
        let running = model.runtime[profile.id]?.state == .open
        let opening = model.opening.contains(profile.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.tertiary)
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
                Button { activate(profile) } label: {
                    HStack {
                        ProfileGlyph(profile: profile)
                            .font(.title2)
                        VStack(alignment: .leading) {
                            Text(profile.name).font(.headline).lineLimit(1)
                            Text(status(for: profile)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(profile.name)
                .accessibilityValue(status(for: profile))
                .accessibilityHint("Open or switch to this profile")
                .disabled(opening)

                ControlGroup {
                    Button("Edit") { editingProfile = profile }
                        .accessibilityLabel("Edit \(profile.name)")
                    Button("Quit") { quittingProfile = profile }
                        .accessibilityLabel("Quit \(profile.name)")
                        .disabled(!running)
                    Button { activate(profile) } label: {
                        Text(running ? "Switch" : "Open").frame(minWidth: 44)
                    }
                    .accessibilityLabel(running ? "Switch to \(profile.name)" : "Open \(profile.name)")
                    .disabled(opening)
                }
                .fixedSize()
            }
            ManagerUsageView(profile: profile, snapshot: snapshot)
        }
        .padding(.vertical, 6)
    }

    private func activate(_ profile: Profile) {
        model.selectedProfileID = profile.id
        model.open(profile)
    }

    private func reorder(_ source: IndexSet, _ destination: Int) {
        let ids = profiles.map(\.id)
        guard source.count == 1, let index = source.first, ids.indices.contains(index),
              (0...ids.count).contains(destination), destination != index, destination != index + 1 else { return }
        model.order = .manual
        model.reorderManually(moving: ids[index], before: destination < ids.count ? ids[destination] : nil,
                              visibleIDs: ids)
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
