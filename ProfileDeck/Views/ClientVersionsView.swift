import SwiftUI
import UniformTypeIdentifiers

struct ClientVersionsView: View {
    var model: AppModel
    var createProfile: (ClientBuild) -> Void
    @State private var importing = false
    @State private var downloading = false
    @State private var selected: ClientBuild?
    @State private var busy = false
    @State private var version = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("ChatGPT Versions").font(.title2.weight(.semibold))
                    Text("Keep verified desktop builds available for separate profiles.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Download…", systemImage: "arrow.down.circle") { downloading = true }
                    .disabled(busy || model.isDemo)
                Button("Import App…", systemImage: "plus") { importing = true }
                    .disabled(busy || model.isDemo)
            }
            if let error { Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.red) }
            if busy { ProgressView("Checking signed desktop build…").controlSize(.small) }
            if model.clientBuilds.isEmpty {
                ContentUnavailableView("No retained builds", systemImage: "square.stack.3d.up", description: Text("Download an exact release or import an already downloaded official ChatGPT app."))
            } else {
                List(model.clientBuilds) { build in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(build.label).font(.headline)
                                Text("\(build.codexVersion) · \(build.architecture)").font(.caption).foregroundStyle(.secondary)
                                Label("Signature checked \(build.verifiedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: "checkmark.shield").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { selected = build } label: {
                                Label(build.qualification.rawValue, systemImage: build.qualification.symbol)
                            }.buttonStyle(.bordered)
                                .tint(qualificationColor(build.qualification))
                                .help("Edit qualification")
                        }
                        if let probe = build.lastProbe {
                            Label("\(probe.profileName) · \(probe.checkedAt.formatted(date: .abbreviated, time: .shortened))", systemImage: probe.passed ? "checkmark.circle" : "exclamationmark.circle")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(probe.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        if !build.qualificationNote.isEmpty {
                            Text(build.qualificationNote).font(.caption).lineLimit(3).foregroundStyle(.secondary)
                        }
                        HStack {
                            if let date = build.qualifiedAt {
                                Text("Qualified \(date.formatted(date: .abbreviated, time: .shortened))").font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Verify", systemImage: "checkmark.shield") { run { try await model.verifyClientBuild(id: build.id) } }
                                .disabled(busy || model.isDemo)
                            Menu("Test Execution", systemImage: "terminal") {
                                ForEach(model.deck.profiles.filter { $0.clientVersionID == build.id }) { profile in
                                    Button(profile.name) { run { _ = try await model.probeClientVersion(profile) } }
                                        .disabled(model.runtime[profile.id]?.state != .closed)
                                }
                                if !model.deck.profiles.contains(where: { $0.clientVersionID == build.id }) {
                                    Text("Create and sign in to a profile first")
                                }
                            }.disabled(busy || model.isDemo)
                            Button("Create Profile", systemImage: "person.crop.circle.badge.plus") { createProfile(build) }
                                .disabled(busy || model.isDemo)
                        }
                    }
                    .padding(.vertical, 6)
                }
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
        .sheet(isPresented: $downloading) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Download a version").font(.headline)
                Text("Enter the exact ChatGPT desktop release. Profile Deck will check its official signature before retaining it.").font(.callout).foregroundStyle(.secondary)
                TextField("26.1212.42035", text: $version).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { downloading = false }
                    Button("Download") { downloading = false; let requested = version.trimmingCharacters(in: .whitespacesAndNewlines); run { _ = try await model.downloadClientBuild(version: requested) } }
                        .keyboardShortcut(.defaultAction).disabled(version.isEmpty)
                }
            }.padding(20).frame(width: 400)
        }
        .sheet(item: $selected) { build in
            BuildQualificationEditor(build: build, model: model)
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
    @State private var note = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(build.label).font(.headline)
            Text(build.codexVersion).font(.caption).foregroundStyle(.secondary)
            Picker("Qualification", selection: $status) {
                ForEach(ClientQualification.allCases, id: \.self) { option in Label(option.rawValue, systemImage: option.symbol).tag(option) }
            }
            Text("Record what worked or failed, including the profile, model and actual test results.").font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $note).font(.body).frame(minHeight: 100)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save Qualification") {
                    busy = true
                    Task { defer { busy = false }; do { try await model.qualifyClientBuild(id: build.id, status: status, note: note); dismiss() } catch { self.error = error.localizedDescription } }
                }.keyboardShortcut(.defaultAction).disabled(note.count > 4000 || busy)
            }
        }.padding(20).frame(width: 440).onAppear { status = build.qualification; note = build.qualificationNote }
    }
}
