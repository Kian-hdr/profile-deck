import SwiftUI
import UniformTypeIdentifiers

struct ClientVersionsView: View {
    var model: AppModel
    var createProfile: (ClientBuild) -> Void
    @State private var selection: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var importing = false
    @State private var editing: ClientBuild?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Installed versions").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Menu {
                    Button("Import local app…", systemImage: "square.and.arrow.down") { importing = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Version library options")
                    .disabled(busy || model.isDemo)
            }.padding(.horizontal, 20).padding(.top, 16)
            if let error { Text(error).font(.caption).foregroundStyle(.red).padding(.horizontal, 20) }
            if model.clientBuilds.isEmpty {
                ContentUnavailableView("No installed versions", systemImage: "shippingbox", description: Text("Choose a version in Add or Edit Profile to download it."))
            } else {
                CardReorderStack(ids: model.clientBuilds.map(\.id), move: { id, before in
                    model.reorderClientVersions(moving: id, before: before)
                }) { id in
                    if let build = model.clientBuilds.first(where: { $0.id == id }) {
                        versionCard(build)
                    }
                }
            }
        }
        .task { await model.refreshClientBuilds() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.refreshClientBuilds() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.applicationBundle]) { result in
            switch result {
            case .success(let url): run { let build = try await model.importClientBuild(url); selection = build.id }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item: $editing) { build in BuildQualificationEditor(build: build, model: model) }
    }

    private func versionCard(_ build: ClientBuild) -> some View {
        let linked = profiles(for: build).map { profile in
            VersionLinkedProfile(profile: profile,
                                 state: model.processState(for: profile.id) ?? .unknown,
                                 probeAvailable: model.runtime[profile.id]?.state == .closed)
        }
        return ClientVersionCard(build: build, linked: linked,
                                 allProfiles: DeckLogic.manuallyOrdered(model.deck.profiles),
                                 expanded: selection == build.id, busy: busy, isDemo: model.isDemo) { action in
            handleCardAction(action, build: build)
        }
    }

    private func handleCardAction(_ action: ClientVersionCardAction, build: ClientBuild) {
        switch action {
        case .toggleDetails:
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                selection = selection == build.id ? nil : build.id
            }
        case .createProfile: createProfile(build)
        case .editQualification: editing = build
        case .verifySignature: run { try await model.verifyClientBuild(id: build.id) }
        case .move(let offset): moveBuild(build.id, offset: offset)
        case .assign(let profile): run { try await model.selectVersion(for: profile.id, retainedID: build.id) }
        case .probe(let profile): run { _ = try await model.probeClientVersion(profile) }
        case .open(let profile):
            if profile.pendingClientVersion == build.id { model.restartWithSelectedVersion(profile) }
            else { model.activateProfile(profile) }
        }
    }

    private func moveBuild(_ id: String, offset: Int) {
        let ids = model.clientBuilds.map(\.id)
        guard let index = ids.firstIndex(of: id) else { return }
        let target = index + offset
        guard ids.indices.contains(target) else { return }
        let before = offset < 0 ? ids[target] : (ids.indices.contains(target + 1) ? ids[target + 1] : nil)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
            model.reorderClientVersions(moving: id, before: before)
        }
    }

    private func profiles(for build: ClientBuild) -> [Profile] {
        DeckLogic.manuallyOrdered(model.deck.profiles).filter { profile in
            if profile.pendingClientVersion == build.id || profile.clientVersionID == build.id { return true }
            if profile.clientVersionID == nil {
                let version = model.runtime[profile.id]?.appVersion ?? Bundle(path: profile.appPath)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                return version == build.version
            }
            return false
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil
        Task { defer { busy = false }; do { try await action() } catch { self.error = error.localizedDescription } }
    }


}
