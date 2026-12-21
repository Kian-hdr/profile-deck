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
        return CardReorderStack(ids: ordered.map(\.id), move: { id, before in
            reorder(id, before: before, animate: false)
        }) { id in
            if let profile = records[id] {
                profileRow(profile)
                    .modifier(ProfileRowHighlight(keyboardFocused: listFocused && navigatingWithKeyboard && selectedProfileID == profile.id))
            }
        }
    }

    private func profileRow(_ profile: Profile) -> some View {
        let snapshot = model.deck.usage.first { $0.profileID == profile.id }
        let state = model.processState(for: profile.id)
        let running = state == .open
        let transitioning = state?.isTransitioning == true
        let pendingRestart = running && profile.pendingClientVersion != nil
        let isAPI = (snapshot?.observedAuthMode ?? profile.verifiedAuthMode ?? profile.authMode) == .apiKey
        let hasDetailedUsage = isAPI || snapshot?.apiSpend != nil || !(snapshot?.displayWindows.isEmpty ?? true)
        let actionTitle = pendingRestart ? "Restart" : running ? "Switch To" : "Open"
        return GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    ManagerProfileAvatar(profile: profile)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.name).font(.headline).lineLimit(1)
                        HStack(spacing: 7) {
                            processStatus(state)
                            if let version = model.versionLabel(for: profile) {
                                Text("·").foregroundStyle(.tertiary)
                                Text(version).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                            }
                        }.font(.caption)
                        if !hasDetailedUsage && (snapshot?.error != nil || profile.authMode == .apiKey) {
                            Text(profile.authMode == .apiKey ? "API costs unavailable" : "Usage unavailable")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    HStack(spacing: 6) {
                        Button { editingProfile = profile } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.borderless)
                        .disabled(state == .closing)
                        .help("Edit \(profile.name)")
                        .accessibilityLabel("Edit \(profile.name)")
                        if running || state == .closing {
                            Button { quittingProfile = profile } label: {
                                Image(systemName: "power")
                                    .font(.system(size: 15, weight: .medium))
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(.borderless)
                            .disabled(!running)
                            .help("Quit \(profile.name)")
                            .accessibilityLabel("Quit \(profile.name)")
                        }
                        Button {
                            if pendingRestart { model.restartWithSelectedVersion(profile) } else { activate(profile) }
                        } label: {
                            Label(actionTitle, systemImage: pendingRestart ? "arrow.clockwise" : "arrow.up.right")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.regular)
                        .disabled(transitioning)
                        .help("\(actionTitle) \(profile.name)")
                        .accessibilityLabel("\(actionTitle) \(profile.name)")
                    }.fixedSize(horizontal: true, vertical: false)
                }
                if hasDetailedUsage {
                    ManagerUsageView(profile: profile, snapshot: snapshot, billingConnected: model.hasOpenAIBilling(profileID: profile.id))
                        .padding(.leading, 46)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !transitioning { activate(profile) }
        }
        .onTapGesture {
            navigatingWithKeyboard = false
            selectedProfileID = profile.id
            listFocused = true
        }
        .accessibilityHint(transitioning ? "" : "Drag to change order. Double-click to open this profile.")
        .accessibilityAction(named: Text("Move Up")) { moveProfile(profile, by: -1) }
        .accessibilityAction(named: Text("Move Down")) { moveProfile(profile, by: 1) }
        .accessibilityAction(named: Text(actionTitle)) {
            if !transitioning {
                if pendingRestart { model.restartWithSelectedVersion(profile) } else { activate(profile) }
            }
        }
        .accessibilityAddTraits(selectedProfileID == profile.id ? .isSelected : [])
        .contextMenu {
            Button(running ? "Switch to Profile" : "Open Profile") { activate(profile) }
                .disabled(transitioning)
            Button("Edit Profile…") { editingProfile = profile }
                .disabled(state == .closing)
            if running {
                Button("Quit Profile…") { quittingProfile = profile }
            }
            Divider()
            Button("Move Up", systemImage: "arrow.up") { moveProfile(profile, by: -1) }
                .disabled(profiles.first?.id == profile.id)
            Button("Move Down", systemImage: "arrow.down") { moveProfile(profile, by: 1) }
                .disabled(profiles.last?.id == profile.id)
            Divider()
            Button("Remove Registration…", role: .destructive) { removingProfile = profile }
                .disabled(transitioning)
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

    @ViewBuilder private func processStatus(_ state: ProcessState?) -> some View {
        if state == .closing {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                Text(ProcessState.closing.rawValue).font(.caption.weight(.semibold))
            }
        } else {
            steadyProcessStatus(state)
        }
    }

    private func steadyProcessStatus(_ state: ProcessState?) -> some View {
        let symbol: String
        switch state {
        case .open: symbol = "circle.fill"
        case .closed: symbol = "circle"
        case .closing, .launching, nil: symbol = "clock"
        case .unknown: symbol = "questionmark.circle"
        case .unresponsive: symbol = "exclamationmark.circle"
        }
        let title = state == .unresponsive ? "Not Responding" : state?.rawValue ?? "Checking"
        return Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(state == .open ? Color.green : Color.secondary)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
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
