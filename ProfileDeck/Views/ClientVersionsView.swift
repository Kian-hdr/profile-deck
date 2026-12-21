import SwiftUI
import UniformTypeIdentifiers

struct ClientVersionsView: View {
    var model: AppModel
    var createProfile: (ClientBuild) -> Void
    @State private var importing = false
    @State private var selected: ClientBuild?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Installed versions").font(.title2.weight(.semibold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Menu {
                    Button("Import local app…") { importing = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize()
                    .accessibilityLabel("Version library options")
                    .disabled(busy || model.isDemo)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
            if model.clientBuilds.isEmpty {
                ContentUnavailableView("No retained versions", systemImage: "square.stack.3d.up", description: Text("Select a version in Add or Edit Profile to download it automatically."))
            } else {
                List(model.clientBuilds) { build in versionRow(build) }
                    .listStyle(.inset)
            }
        }
        .padding(16)
        .task { await model.refreshClientBuilds() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.refreshClientBuilds() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.applicationBundle]) { result in
            switch result {
            case .success(let url): run { _ = try await model.importClientBuild(url) }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item: $selected) { build in BuildQualificationEditor(build: build, model: model) }
    }

    private func profiles(for build: ClientBuild) -> [Profile] {
        model.deck.profiles.filter { profile in
            if profile.pendingClientVersion == build.id || profile.clientVersionID == build.id { return true }
            if profile.clientVersionID == nil {
                let version = model.runtime[profile.id]?.appVersion ?? Bundle(path: profile.appPath)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                return version == build.version
            }
            return false
        }
    }

    private func versionRow(_ build: ClientBuild) -> some View {
        let linked = profiles(for: build)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(build.label).font(.headline)
                    if build.customName != nil { Text(build.version).font(.subheadline).foregroundStyle(.secondary) }
                    Text("Codex \(build.codexVersion.replacingOccurrences(of: "codex-cli ", with: "")) · Build \(build.build)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button { selected = build } label: {
                    Label(build.qualification.rawValue, systemImage: build.qualification.symbol)
                }.buttonStyle(.bordered).tint(qualificationColor(build.qualification))
                    .help("Edit name and qualification")
                Menu {
                    Button("Create Profile…") { createProfile(build) }
                    Menu("Use for Profile") {
                        ForEach(model.deck.profiles) { profile in
                            Button(profile.name) { run { try await model.selectVersion(for: profile.id, retainedID: build.id) } }
                                .disabled(profile.clientVersionID == build.id && profile.pendingClientVersion == nil)
                        }
                    }
                    Divider()
                    Button("Verify Signature") { run { try await model.verifyClientBuild(id: build.id) } }
                    Menu("Test Execution") {
                        ForEach(linked.filter { $0.clientVersionID == build.id }) { profile in
                            Button(profile.name) { run { _ = try await model.probeClientVersion(profile) } }
                                .disabled(model.runtime[profile.id]?.state != .closed)
                        }
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Options for \(build.version)")
                    .disabled(busy || model.isDemo)
            }
            if linked.isEmpty {
                Text("No profiles assigned").font(.caption).foregroundStyle(.secondary)
            } else {
                ForEach(linked) { profile in
                    HStack(spacing: 7) {
                        ProfileGlyph(profile: profile).font(.subheadline)
                        Text(profile.name).font(.callout.weight(.medium))
                        if profile.pendingClientVersion == build.id { Text("On next open").font(.caption).foregroundStyle(.secondary) }
                        else {
                            Circle().fill(model.runtime[profile.id]?.state == .open ? Color.green : Color.secondary).frame(width: 7, height: 7)
                            Text(model.runtime[profile.id]?.state.rawValue ?? "Unknown").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(profile.pendingClientVersion == build.id && model.runtime[profile.id]?.state == .open ? "Restart" : model.runtime[profile.id]?.state == .open ? "Switch To" : "Open") {
                            if profile.pendingClientVersion == build.id { model.restartWithSelectedVersion(profile) } else { model.activateProfile(profile) }
                        }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(model.processState(for: profile.id)?.isTransitioning == true)
                    }
                }
            }
            if let probe = build.lastProbe {
                Label(probe.passed ? "Execution probe passed" : "Execution probe incomplete", systemImage: probe.passed ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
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
