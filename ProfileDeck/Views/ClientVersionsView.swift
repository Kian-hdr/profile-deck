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

    private var selectedBuild: ClientBuild? { model.clientBuilds.first { $0.id == selection } }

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
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.clientBuilds) { build in versionCard(build) }
                    }.padding(16)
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
                        .padding(.top, 14)
                        .transition(.opacity)
                }
            }.padding(5)
        }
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

    private func versionDetail(_ build: ClientBuild, linked: [Profile]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Profiles").font(.subheadline.weight(.semibold))
                Spacer()
                Menu {
                    ForEach(model.deck.profiles) { profile in
                        Button(profile.name) { run { try await model.selectVersion(for: profile.id, retainedID: build.id) } }
                            .disabled(profile.clientVersionID == build.id && profile.pendingClientVersion == nil)
                    }
                } label: { Label("Assign to", systemImage: "person.crop.circle.badge.plus") }
                    .fixedSize().disabled(busy || model.isDemo)
                Button { createProfile(build) } label: { Label("New Profile", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).disabled(busy || model.isDemo)
            }
            if linked.isEmpty { Text("No profiles assigned").font(.caption).foregroundStyle(.secondary) }
            else {
                VStack(spacing: 10) {
                    ForEach(linked) { profile in
                        HStack(spacing: 10) {
                            ManagerProfileAvatar(profile: profile, size: 24)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(profile.name).font(.subheadline.weight(.medium))
                                if profile.pendingClientVersion == build.id { Text("On next open").font(.caption).foregroundStyle(.secondary) }
                                else { Text(model.runtime[profile.id]?.state.rawValue ?? "Unknown").font(.caption).foregroundStyle(model.runtime[profile.id]?.state == .open ? Color.green : .secondary) }
                            }
                            Spacer(minLength: 4)
                            Button {
                                if profile.pendingClientVersion == build.id { model.restartWithSelectedVersion(profile) } else { model.activateProfile(profile) }
                            } label: {
                                let action = profile.pendingClientVersion == build.id && model.runtime[profile.id]?.state == .open ? "Restart" : model.runtime[profile.id]?.state == .open ? "Switch To" : "Open"
                                Label(action, systemImage: action == "Restart" ? "arrow.clockwise" : "arrow.up.right")
                            }.buttonStyle(.bordered).controlSize(.regular)
                                .disabled(model.processState(for: profile.id)?.isTransitioning == true)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                if !build.qualificationNote.isEmpty {
                    Text(build.qualificationNote).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                if let probe = build.lastProbe {
                    Label(probe.passed ? "Execution probe passed" : "Execution probe incomplete", systemImage: probe.passed ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Text("Build \(build.build) · Signature verified \(build.verifiedAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption2).foregroundStyle(.secondary)
                    Spacer()
                    Button { editing = build } label: { Label("Edit", systemImage: "pencil") }
                        .buttonStyle(.bordered).controlSize(.regular)
                    Menu {
                        Button("Verify Signature", systemImage: "checkmark.shield") { run { try await model.verifyClientBuild(id: build.id) } }
                        Menu("Test Execution") {
                            ForEach(linked.filter { $0.clientVersionID == build.id }) { profile in
                                Button(profile.name) { run { _ = try await model.probeClientVersion(profile) } }
                                    .disabled(model.runtime[profile.id]?.state != .closed)
                            }
                        }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().accessibilityLabel("Version tools")
                }
            }
        }.padding(.horizontal, 8).padding(.bottom, 5)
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
