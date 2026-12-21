import SwiftUI

struct RootView: View {
    @Bindable var model: AppModel
    @State private var selectedProfileID: UUID?
    @State private var navigatingWithKeyboard = false
    @FocusState private var listFocused: Bool
    private struct CreationRequest: Identifiable { let id = UUID(); let versionID: String? }
    @State private var creationRequest: CreationRequest?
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
                        if let id { scroll.scrollTo(id) }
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

    @ViewBuilder private var profileList: some View {
        ScrollView {
            if #available(macOS 27, *) {
                LazyVStack(spacing: 10) { profileRows.reorderable() }
                    .reorderContainer(for: Profile.self) { difference in
                        guard let id = difference.sources.first else { return }
                        switch difference.destination.position {
                        case .before(let next): reorder(id, before: next)
                        case .end: reorder(id, before: nil)
                        }
                    }
                    .padding(16)
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(profiles) { profile in
                        profileCard(profile)
                            .dropDestination(for: String.self) { values, _ in
                                guard let text = values.first, let source = UUID(uuidString: text), source != profile.id,
                                      profiles.contains(where: { $0.id == source }) else { return false }
                                reorder(source, before: profile.id); return true
                            }
                    }
                }.padding(16)
            }
        }
    }

    private var profileRows: some DynamicViewContent {
        ForEach(profiles) { profile in profileCard(profile) }
    }

    private func profileCard(_ profile: Profile) -> some View {
        profileRow(profile)
            .id(profile.id)
            .modifier(ProfileRowHighlight(keyboardFocused: listFocused && navigatingWithKeyboard && selectedProfileID == profile.id))
    }

    private func profileRow(_ profile: Profile) -> some View {
        let snapshot = model.deck.usage.first { $0.profileID == profile.id }
        let state = model.processState(for: profile.id)
        let running = state == .open
        let transitioning = state?.isTransitioning == true
        let pendingRestart = running && profile.pendingClientVersion != nil
        let hasDetailedUsage = snapshot?.apiSpend != nil || !(snapshot?.windows.isEmpty ?? true)
        let actionTitle = pendingRestart ? "Restart" : running ? "Switch To" : "Open"
        return GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    dragHandle(for: profile)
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
                    HStack(spacing: 8) {
                        Button { editingProfile = profile } label: { Label("Edit", systemImage: "pencil") }
                            .buttonStyle(.bordered).controlSize(.regular)
                            .disabled(state == .closing)
                            .accessibilityLabel("Edit \(profile.name)")
                        if running || state == .closing {
                            Button { quittingProfile = profile } label: { Label("Quit", systemImage: "power") }
                                .buttonStyle(.bordered).controlSize(.regular).disabled(!running)
                                .accessibilityLabel("Quit \(profile.name)")
                        }
                        let primary = Button {
                            if pendingRestart { model.restartWithSelectedVersion(profile) } else { activate(profile) }
                        } label: { Label(actionTitle, systemImage: pendingRestart ? "arrow.clockwise" : "arrow.up.right") }
                        .controlSize(.regular)
                        .disabled(transitioning)
                        .accessibilityLabel("\(actionTitle) \(profile.name)")
                        if running { primary.buttonStyle(.borderedProminent) }
                        else { primary.buttonStyle(.bordered) }
                    }.fixedSize(horizontal: true, vertical: false)
                }
                if hasDetailedUsage {
                    ManagerUsageView(profile: profile, snapshot: snapshot)
                        .padding(.leading, 56)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
        .contentShape(Rectangle())
        .gesture(TapGesture(count: 2).onEnded {
            if !transitioning { activate(profile) }
        })
        .simultaneousGesture(TapGesture().onEnded {
            navigatingWithKeyboard = false
            selectedProfileID = profile.id
            listFocused = true
        })
        .accessibilityHint(transitioning ? "" : "Double-click to open this profile")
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
            Button("Remove Registration…", role: .destructive) { removingProfile = profile }
                .disabled(transitioning)
        }
    }

    @ViewBuilder private func dragHandle(for profile: Profile) -> some View {
        let handle = Image(systemName: "line.3.horizontal")
            .font(.caption).foregroundStyle(.tertiary)
            .help("Drag to reorder").accessibilityHidden(true)
        if #available(macOS 27, *) { handle }
        else { handle.draggable(profile.id.uuidString) }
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
