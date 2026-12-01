import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @State private var selectedProfileID: UUID?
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
            profileList
            .listStyle(.inset)
            .accessibilityLabel("Profiles")
            .onKeyPress(.return) {
                guard let profile = profiles.first(where: { $0.id == selectedProfileID }),
                      !model.opening.contains(profile.id) else { return .ignored }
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

    @ViewBuilder private var profileList: some View {
        if #available(macOS 27, *) {
            List(selection: $selectedProfileID) {
                profileRows.reorderable()
            }
            .reorderContainer(for: Profile.self) { difference in
                guard let id = difference.sources.first else { return }
                switch difference.destination.position {
                case .before(let next): reorder(id, before: next)
                case .end: reorder(id, before: nil)
                }
            }
        } else {
            List(selection: $selectedProfileID) {
                profileRows.onMove(perform: reorder)
            }
        }
    }

    private var profileRows: some DynamicViewContent {
        ForEach(profiles) { profile in
            profileRow(profile)
                .tag(profile.id)
                .contextMenu {
                    Button("Remove Registration…", role: .destructive) {
                        removingProfile = profile
                    }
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
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if !opening { activate(profile) }
                })
                .accessibilityHint("Double-click to open this profile")

                HStack(spacing: 6) {
                    rowAction("Edit \(profile.name)", symbol: "pencil") { editingProfile = profile }
                    rowAction("Quit \(profile.name)", symbol: "power") { quittingProfile = profile }
                        .disabled(!running)
                    rowAction(running ? "Switch to \(profile.name)" : "Open \(profile.name)",
                              symbol: "arrow.up.right") { activate(profile) }
                        .disabled(opening)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
            ManagerUsageView(profile: profile, snapshot: snapshot)
        }
        .padding(.vertical, 6)
    }

    private func rowAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 17, height: 15)
        }
        .help(title)
        .accessibilityLabel(title)
    }

    private func activate(_ profile: Profile) {
        selectedProfileID = profile.id
        model.selectedProfileID = profile.id
        model.open(profile)
    }

    private func reorder(_ source: IndexSet, _ destination: Int) {
        let ids = profiles.map(\.id)
        guard source.count == 1, let index = source.first, ids.indices.contains(index),
              (0...ids.count).contains(destination), destination != index, destination != index + 1 else { return }
        reorder(ids[index], before: destination < ids.count ? ids[destination] : nil)
    }

    private func reorder(_ id: UUID, before next: UUID?) {
        guard id != next else { return }
        model.order = .manual
        model.reorderManually(moving: id, before: next, visibleIDs: profiles.map(\.id))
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
