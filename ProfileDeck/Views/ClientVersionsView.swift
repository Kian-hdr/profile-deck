import SwiftUI
import UniformTypeIdentifiers

struct ClientVersionsView: View {
    var model: AppModel
    var createProfile: (ClientBuild) -> Void
    @State private var selection: String?
    @State private var importing = false
    @State private var editing: ClientBuild?
    @State private var busy = false
    @State private var error: String?

    private var selectedBuild: ClientBuild? { model.clientBuilds.first { $0.id == selection } }

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Versions").font(.headline)
                    Spacer()
                    Menu {
                        Button("Import local app…") { importing = true }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
                        .accessibilityLabel("Version library options")
                        .disabled(busy || model.isDemo)
                }.padding(.horizontal, 12).padding(.top, 12)
                List(model.clientBuilds, selection: $selection) { build in
                    HStack(spacing: 8) {
                        Image(systemName: build.qualification.symbol)
                            .foregroundStyle(qualificationColor(build.qualification))
                            .font(.system(size: 15))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(build.label).font(.subheadline.weight(.medium)).lineLimit(1)
                            let count = profiles(for: build).count
                            Text("\(count) \(count == 1 ? "profile" : "profiles")").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.tag(build.id).padding(.vertical, 5)
                }.listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
            }.frame(minWidth: 172, idealWidth: 206, maxWidth: 230)
                .background(.regularMaterial)
            if let build = selectedBuild {
                ScrollView {
                    versionDetail(build).padding(20).frame(maxWidth: 760)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No version selected", systemImage: "square.stack.3d.up", description: Text("Choose a retained build, or select a version in Add Profile."))
                    .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { await model.refreshClientBuilds(); reconcileSelection() }
        .onChange(of: model.clientBuilds) { _, _ in reconcileSelection() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await model.refreshClientBuilds(); reconcileSelection() } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.applicationBundle]) { result in
            switch result {
            case .success(let url): run { let build = try await model.importClientBuild(url); selection = build.id }
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .sheet(item: $editing) { build in BuildQualificationEditor(build: build, model: model) }
    }

    private func reconcileSelection() {
        if !model.clientBuilds.contains(where: { $0.id == selection }) { selection = model.clientBuilds.first?.id }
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

    private func versionDetail(_ build: ClientBuild) -> some View {
        let linked = profiles(for: build)
        return VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(build.label).font(.title2.weight(.semibold))
                    if build.customName != nil { Text(build.version).font(.subheadline).foregroundStyle(.secondary) }
                    Label(build.qualification.rawValue, systemImage: build.qualification.symbol)
                        .font(.subheadline).foregroundStyle(qualificationColor(build.qualification))
                }
                Spacer()
                Button("Edit…") { editing = build }.buttonStyle(.bordered)
                if busy { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Text("Codex"); Spacer(); Text(build.codexVersion.replacingOccurrences(of: "codex-cli ", with: "")).foregroundStyle(.secondary) }
                    Divider()
                    HStack { Text("Build"); Spacer(); Text(build.build).foregroundStyle(.secondary) }
                    Divider()
                    HStack {
                        Label("Signature", systemImage: "checkmark.shield")
                        Spacer()
                        Text(build.verifiedAt.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                }.font(.subheadline).padding(4)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Profiles").font(.headline)
                    Spacer()
                    Menu("Assign to…") {
                        ForEach(model.deck.profiles) { profile in
                            Button(profile.name) { run { try await model.selectVersion(for: profile.id, retainedID: build.id) } }
                                .disabled(profile.clientVersionID == build.id && profile.pendingClientVersion == nil)
                        }
                    }.fixedSize().disabled(busy || model.isDemo)
                    Button("New Profile", systemImage: "plus") { createProfile(build) }
                        .buttonStyle(.borderedProminent).disabled(busy || model.isDemo)
                }
                GroupBox {
                    VStack(spacing: 0) {
                        if linked.isEmpty {
                            Text("No profiles assigned").foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                        }
                        ForEach(linked) { profile in
                            if profile.id != linked.first?.id { Divider().padding(.leading, 42) }
                            HStack(spacing: 9) {
                                ManagerProfileAvatar(profile: profile, size: 24)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(profile.name).font(.subheadline.weight(.medium))
                                    if profile.pendingClientVersion == build.id { Text("On next open").font(.caption).foregroundStyle(.secondary) }
                                    else { Text(model.runtime[profile.id]?.state.rawValue ?? "Unknown").font(.caption).foregroundStyle(model.runtime[profile.id]?.state == .open ? Color.green : .secondary) }
                                }
                                Spacer(minLength: 4)
                                Button(profile.pendingClientVersion == build.id && model.runtime[profile.id]?.state == .open ? "Restart" : model.runtime[profile.id]?.state == .open ? "Switch To" : "Open") {
                                    if profile.pendingClientVersion == build.id { model.restartWithSelectedVersion(profile) } else { model.activateProfile(profile) }
                                }.buttonStyle(.bordered).controlSize(.small)
                                    .disabled(model.processState(for: profile.id)?.isTransitioning == true)
                            }.padding(9)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Qualification").font(.headline)
                GroupBox {
                    VStack(alignment: .leading, spacing: 9) {
                        if !build.qualificationNote.isEmpty { Text(build.qualificationNote).font(.subheadline).foregroundStyle(.secondary) }
                        if let date = build.qualifiedAt { Text("Updated \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary) }
                        if let probe = build.lastProbe {
                            Label(probe.passed ? "Execution probe passed" : "Execution probe incomplete", systemImage: probe.passed ? "checkmark.circle" : "exclamationmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("Verify Signature") { run { try await model.verifyClientBuild(id: build.id) } }
                                .controlSize(.small)
                            Spacer()
                            Menu("Test Execution") {
                                ForEach(linked.filter { $0.clientVersionID == build.id }) { profile in
                                    Button(profile.name) { run { _ = try await model.probeClientVersion(profile) } }
                                        .disabled(model.runtime[profile.id]?.state != .closed)
                                }
                            }.controlSize(.small).disabled(busy || model.isDemo || !linked.contains(where: { $0.clientVersionID == build.id }))
                        }
                    }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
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
