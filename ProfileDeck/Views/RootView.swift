import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @State private var selectedProfileID: UUID?
    @State private var navigatingWithKeyboard = false
    @FocusState private var listFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private struct CreationRequest: Identifiable { let id = UUID(); let versionID: String? }
    @State private var creationRequest: CreationRequest?
    @State private var editingProfile: Profile?
    @State private var removingProfile: Profile?
    @State private var quittingProfile: Profile?

    private var profiles: [Profile] {
        DeckLogic.manuallyOrdered(model.deck.profiles)
    }

    private var tabs: some View {
        TabView(selection: $model.section) {
            Tab("Profiles", systemImage: "person.crop.rectangle.stack", value: AppSection.profiles) {
                content
            }
            Tab("Versions", systemImage: "square.stack.3d.up", value: AppSection.versions) {
                ClientVersionsView(model: model) { build in
                    creationRequest = CreationRequest(versionID: build.id)
                }
            }
            Tab("Settings", systemImage: "gear", value: AppSection.settings) {
                DeckSettingsView(model: model)
            }
        }
        .navigationTitle("Profile Deck")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if model.section == .profiles {
                    Button { creationRequest = CreationRequest(versionID: nil) } label: {
                        Label("Add Profile", systemImage: "plus")
                    }
                    .help("Add Profile")
                    .keyboardShortcut("n")
                    .disabled(!model.storageAvailable || model.isLoading)
                }
            }
        }
    }

    var body: some View {
        tabs
            .onChange(of: model.requestedEditorProfileID, initial: true) { _, id in
                presentRequestedEditor(id)
            }
            .sheet(item: $creationRequest) { request in ProfileEditor(model: model, preferredVersionID: request.versionID) }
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
                set: { if !$0 { model.dismissQuitAlert() } }
            )) {
                if let offer = model.forceQuitOffer {
                    Button("Force Quit", role: .destructive) { model.confirmForceQuit(offer.profile, identity: offer.identity) }
                    Button("Cancel", role: .cancel) { model.dismissQuitAlert() }
                } else {
                    if model.errorOffersAccessibility {
                        Button("Open Accessibility Settings…") { model.openAccessibilitySettings() }
                    }
                    Button("OK") { model.errorMessage = nil }
                }
            } message: {
                Text(model.errorMessage ?? "")
            }
    }

    private func presentRequestedEditor(_ id: UUID?) {
        guard let id else { return }
        model.requestedEditorProfileID = nil
        guard creationRequest == nil, editingProfile == nil,
              removingProfile == nil, quittingProfile == nil,
              let profile = model.deck.profiles.first(where: { $0.id == id }) else { return }
        model.section = .profiles
        selectedProfileID = id
        editingProfile = profile
    }

    @ViewBuilder private var content: some View {
        if !model.storageAvailable {
            ContentUnavailableView("Profile storage unavailable", systemImage: "externaldrive.badge.exclamationmark",
                                   description: Text(model.storageFailure ?? "Reopen Profile Deck to retry."))
        } else if !profiles.isEmpty {
            ScrollViewReader { scroll in
                profileList
                    .accessibilityLabel("Profiles")
                    .focusable()
                    .focused($listFocused)
                    .focusEffectDisabled()
                    .defaultFocus($listFocused, true)
                    .onChange(of: model.selectedProfileID, initial: true) { _, id in
                        if let id { selectedProfileID = id }
                    }
                    .onKeyPress(.upArrow) { selectAdjacent(-1) }
                    .onKeyPress(.downArrow) { selectAdjacent(1) }
                    .onKeyPress(.return) {
                        guard let profile = profiles.first(where: { $0.id == selectedProfileID }),
                              model.processState(for: profile.id)?.isTransitioning != true else { return .ignored }
                        activate(profile)
                        return .handled
                    }
                    .onChange(of: selectedProfileID) { _, id in
                        // Pointer selection must not scroll the card while a drag
                        // system is moving its placeholder or returning it.
                        if navigatingWithKeyboard, let id { scroll.scrollTo(id) }
                    }
            }
        } else if model.isLoading || !model.registryLoaded {
            ProgressView("Loading profiles…")
        } else {
            ContentUnavailableView {
                Label("No Profiles", systemImage: "person.crop.rectangle.stack")
            } actions: {
                Button("Add Profile") { creationRequest = CreationRequest(versionID: nil) }
            }
        }
    }

    private var profileList: some View {
        let ordered = profiles
        let records = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
        let snapshots = Dictionary(model.deck.usage.map { ($0.profileID, $0) }, uniquingKeysWith: { first, _ in first })
        return CardReorderStack(ids: ordered.map(\.id), move: { id, before in
            reorder(id, before: before, animate: false)
        }) { id in
            if let profile = records[id] {
                ManagerProfileCard(profile: profile, snapshot: snapshots[profile.id],
                                   state: model.processState(for: profile.id),
                                   versionLabel: model.versionLabel(for: profile),
                                   billingConnected: model.hasOpenAIBilling(profileID: profile.id),
                                   selected: selectedProfileID == profile.id,
                                   canMoveUp: ordered.first?.id != profile.id,
                                   canMoveDown: ordered.last?.id != profile.id) { action in
                    handleCardAction(action, profile: profile)
                }
                .modifier(ProfileRowHighlight(keyboardFocused: listFocused && navigatingWithKeyboard && selectedProfileID == profile.id))
            }
        }
    }

    private func handleCardAction(_ action: ManagerProfileCardAction, profile: Profile) {
        switch action {
        case .select:
            navigatingWithKeyboard = false
            selectedProfileID = profile.id
            listFocused = true
        case .activate: activate(profile)
        case .restart: model.restartWithSelectedVersion(profile)
        case .edit: editingProfile = profile
        case .quit: quittingProfile = profile
        case .remove: removingProfile = profile
        case .move(let offset): moveProfile(profile, by: offset)
        }
    }

    private func selectAdjacent(_ offset: Int) -> KeyPress.Result {
        let ids = profiles.map(\.id)
        guard !ids.isEmpty else { return .ignored }
        navigatingWithKeyboard = true
        if let current = ids.firstIndex(where: { $0 == selectedProfileID }) {
            selectedProfileID = ids[min(ids.count - 1, max(0, current + offset))]
        } else {
            selectedProfileID = ids.first
        }
        return .handled
    }

    private func activate(_ profile: Profile) {
        selectedProfileID = profile.id
        model.activateProfile(profile)
    }

    private func moveProfile(_ profile: Profile, by offset: Int) {
        let ids = profiles.map(\.id)
        guard let index = ids.firstIndex(of: profile.id), ids.indices.contains(index + offset) else { return }
        let destination = offset < 0 ? index + offset : index + offset + 1
        reorder(profile.id, before: destination < ids.count ? ids[destination] : nil, animate: true)
    }

    private func reorder(_ id: UUID, before next: UUID?, animate: Bool) {
        let ids = profiles.map(\.id)
        guard id != next, ids.contains(id), next.map({ ids.contains($0) }) ?? true else { return }
        model.order = .manual
        if animate && !reduceMotion {
            withAnimation(.smooth(duration: 0.25)) {
                model.reorderManually(moving: id, before: next, visibleIDs: ids)
            }
        } else {
            model.reorderManually(moving: id, before: next, visibleIDs: ids)
        }
    }

    private func confirmation(_ profile: Binding<Profile?>) -> Binding<Bool> {
        Binding(get: { profile.wrappedValue != nil },
                set: { if !$0 { profile.wrappedValue = nil } })
    }
}

private struct ProfileRowHighlight: ViewModifier {
    let keyboardFocused: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if keyboardFocused {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}
