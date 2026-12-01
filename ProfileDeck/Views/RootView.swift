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
        content
            .navigationTitle("Profile Deck")
            .toolbar {
                ToolbarItem {
                    Button { addingProfile = true } label: {
                        Label("Add Profile", systemImage: "plus")
                    }
                    .help("Add Profile")
                    .keyboardShortcut("n")
                    .disabled(!model.storageAvailable || model.isLoading)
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
                    HStack(spacing: 12) {
                        profileRow(profile)
                        Button("Edit") { editingProfile = profile }
                            .buttonStyle(.borderless)
                            .help("Change nickname or color")
                            .accessibilityLabel("Edit \(profile.name)")
                        if model.runtime[profile.id]?.state == .open {
                            Button("Quit…") { quittingProfile = profile }
                                .buttonStyle(.borderless)
                                .help("Quit this profile")
                                .accessibilityLabel("Quit \(profile.name)")
                        }
                        Menu { profileActions(profile) } label: {
                            Label("Actions for \(profile.name)", systemImage: "ellipsis.circle")
                                .labelStyle(.iconOnly)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Reorder or remove \(profile.name)")
                    }
                    .tag(profile.id)
                    .contextMenu { profileActions(profile) }
                }
            }
            .listStyle(.inset)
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

    private func profileRow(_ profile: Profile) -> some View {
        Button {
            activate(profile)
        } label: {
            HStack(spacing: 10) {
                ProfileGlyph(profile: profile)
                    .font(.system(size: 18))
                    .frame(width: 32, height: 32)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.body.weight(.semibold)).lineLimit(1)
                    if let usage = usageLabel(for: profile) {
                        Text(usage).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 10)
                if model.opening.contains(profile.id) {
                    ProgressView().controlSize(.small).accessibilityLabel("Opening")
                } else {
                    Text(status(for: profile)).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(profile.name)
        .accessibilityValue(status(for: profile))
        .accessibilityHint("Open or switch to this profile")
        .disabled(model.opening.contains(profile.id))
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

    private func usageLabel(for profile: Profile) -> String? {
        guard let snapshot = model.deck.usage.first(where: { $0.profileID == profile.id }),
              let window = snapshot.windows.filter({ $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) })
                .max(by: { $0.usedPercent < $1.usedPercent }) else { return nil }
        let percentage = (window.usedPercent / 100).formatted(.percent.precision(.fractionLength(0)))
        let label = "\(window.label) · \(percentage) used"
        if snapshot.error == nil && snapshot.isFresh() { return label }
        return "\(label) · \(snapshot.observedAt.formatted(date: .abbreviated, time: .shortened))"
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
