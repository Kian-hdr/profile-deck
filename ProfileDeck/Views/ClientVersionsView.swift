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
        let linked = profiles(for: build)
        return GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                let expanded = selection == build.id
                Button {
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
                        selection = expanded ? nil : build.id
                    }
                } label: {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "macwindow")
                            .font(.system(size: 26, weight: .regular)).foregroundStyle(.secondary)
                            .frame(width: 36, height: 36).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(build.label).font(.headline).lineLimit(1)
                            let codex = build.codexVersion.replacingOccurrences(of: "codex-cli ", with: "")
                            Text("\(build.customName == nil ? "" : build.version + " · ")Codex \(codex) · \(linked.count) \(linked.count == 1 ? "profile" : "profiles")")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Label(build.qualification.rawValue, systemImage: build.qualification.symbol)
                            .font(.caption).foregroundStyle(qualificationColor(build.qualification)).lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .frame(width: 24, height: 24)
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(build.label), \(linked.count) \(linked.count == 1 ? "profile" : "profiles"), \(build.qualification.rawValue)")
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hide version details" : "Show version details")
                if expanded {
                    versionDetail(build, linked: linked)
                        .padding(.leading, 48)
                        .padding(.trailing, 4)
                        .padding(.top, 16)
                        .transition(.opacity)
                }
            }.padding(5)
        }
        .accessibilityAction(named: Text("Move Up")) { moveBuild(build.id, offset: -1) }
        .accessibilityAction(named: Text("Move Down")) { moveBuild(build.id, offset: 1) }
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

    private func versionDetail(_ build: ClientBuild, linked: [Profile]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Profiles").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(DeckLogic.manuallyOrdered(model.deck.profiles)) { profile in
                            Button(profile.name) { run { try await model.selectVersion(for: profile.id, retainedID: build.id) } }
                                .disabled(profile.clientVersionID == build.id && profile.pendingClientVersion == nil)
                        }
                    } label: {
                        Label("Assign to", systemImage: "person.crop.circle.badge.plus")
                    }
                    .menuStyle(.borderlessButton).fixedSize().disabled(busy || model.isDemo)
                    Button { createProfile(build) } label: {
                        Label("New Profile", systemImage: "plus")
                    }
                    .buttonStyle(.glass).controlSize(.regular).fixedSize()
                    .disabled(busy || model.isDemo)
                }
                if linked.isEmpty {
                    Text("No profiles assigned").font(.caption).foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        ForEach(linked) { profile in
                            profileRow(profile, build: build)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("Build \(build.build) · Signature verified \(build.verifiedAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button { editing = build } label: {
                        Image(systemName: "pencil").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless).controlSize(.regular)
                    .help("Edit version qualification")
                    .accessibilityLabel("Edit version qualification")
                    .disabled(busy || model.isDemo)
                    Menu {
                        Button("Verify Signature", systemImage: "checkmark.shield") { run { try await model.verifyClientBuild(id: build.id) } }
                        Menu("Test Execution") {
                            ForEach(linked.filter { $0.clientVersionID == build.id }) { profile in
                                Button(profile.name) { run { _ = try await model.probeClientVersion(profile) } }
                                    .disabled(model.runtime[profile.id]?.state != .closed)
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle").frame(width: 24, height: 24) }
                        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel("Version tools")
                }
                if !build.qualificationNote.isEmpty {
                    Text(build.qualificationNote).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        .help(build.qualificationNote)
                }
                if let probe = build.lastProbe {
                    Label(probe.passed ? "Execution probe passed" : "Execution probe incomplete", systemImage: probe.passed ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func profileRow(_ profile: Profile, build: ClientBuild) -> some View {
        let pending = profile.pendingClientVersion == build.id
        let state = model.processState(for: profile.id) ?? .unknown
        let open = state == .open
        let action = pending && open ? "Restart" : open ? "Switch To" : "Open"
        return GridRow(alignment: .center) {
            HStack(spacing: 10) {
                ManagerProfileAvatar(profile: profile, size: 24)
                Text(profile.name).font(.subheadline.weight(.medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if pending {
                Label("On next open", systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Label(state.rawValue, systemImage: open ? "circle.fill" : "circle")
                    .font(.caption).foregroundStyle(open ? Color.green : .secondary)
            }
            Button {
                if pending { model.restartWithSelectedVersion(profile) } else { model.activateProfile(profile) }
            } label: {
                Label(action, systemImage: action == "Restart" ? "arrow.clockwise" : "arrow.up.right")
                    .frame(minWidth: 76)
            }
            .buttonStyle(.glass).controlSize(.regular)
            .disabled(state.isTransitioning)
            .help("\(action) \(profile.name)")
            .accessibilityLabel("\(action) \(profile.name)")
        }
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        busy = true; error = nil
        Task { defer { busy = false }; do { try await action() } catch { self.error = error.localizedDescription } }
    }

    private func qualificationColor(_ status: ClientQualification) -> Color {
        switch status { case .untested: .secondary; case .working: .green; case .failing: .red; case .limited: .orange }
    }
}

private struct BuildQualificationEditor: View {
    let build: ClientBuild
    var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var status: ClientQualification = .untested
    @State private var name = ""
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(build.version).font(.headline)
            TextField("Name (optional)", text: $name).textFieldStyle(.roundedBorder)
            Picker("Status", selection: $status) {
                ForEach(ClientQualification.allCases, id: \.self) { option in Label(option.rawValue, systemImage: option.symbol).tag(option) }
            }
            Text("Notes").font(.subheadline).foregroundStyle(.secondary)
            TextEditor(text: $note).font(.body).frame(minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    busy = true
                    Task { defer { busy = false }; do { try await model.qualifyClientBuild(id: build.id, status: status, note: note, name: name); dismiss() } catch { self.error = error.localizedDescription } }
                }.keyboardShortcut(.defaultAction).disabled(note.count > 4000 || name.count > 80 || busy)
            }
        }.padding(20).frame(width: 440).onAppear { status = build.qualification; note = build.qualificationNote; name = build.customName ?? "" }
    }
}
