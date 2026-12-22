import SwiftUI

struct VersionLinkedProfile: Identifiable {
    let profile: Profile
    let state: ProcessState
    let probeAvailable: Bool
    var id: UUID { profile.id }
}

enum ClientVersionCardAction {
    case toggleDetails, createProfile, editQualification, verifySignature
    case move(Int), assign(Profile), probe(Profile), open(Profile)
}

/// A version card presents one installed build and emits user actions. The
/// library scene coordinates pending work, sheets and persisted assignments.
struct ClientVersionCard: View {
    let build: ClientBuild
    let linked: [VersionLinkedProfile]
    let allProfiles: [Profile]
    let expanded: Bool
    let busy: Bool
    let isDemo: Bool
    let onAction: (ClientVersionCardAction) -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    onAction(.toggleDetails)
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
                    versionDetail
                        .padding(.leading, 48)
                        .padding(.trailing, 4)
                        .padding(.top, 16)
                        .transition(.opacity)
                }
            }.padding(5)
        }
        .accessibilityAction(named: Text("Move Up")) { onAction(.move(-1)) }
        .accessibilityAction(named: Text("Move Down")) { onAction(.move(1)) }
    }


    private var versionDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Profiles").font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Menu {
                        ForEach(allProfiles) { profile in
                            Button(profile.name) { onAction(.assign(profile)) }
                                .disabled(profile.clientVersionID == build.id && profile.pendingClientVersion == nil)
                        }
                    } label: {
                        Label("Assign to", systemImage: "person.crop.circle.badge.plus")
                    }
                    .menuStyle(.borderlessButton).fixedSize().disabled(busy || isDemo)
                    Button { onAction(.createProfile) } label: {
                        Label("New Profile", systemImage: "plus")
                    }
                    .buttonStyle(.glass).controlSize(.regular).fixedSize()
                    .disabled(busy || isDemo)
                }
                if linked.isEmpty {
                    Text("No profiles assigned").font(.caption).foregroundStyle(.secondary)
                } else {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                        ForEach(linked) { profile in
                            profileRow(profile)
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
                    Button { onAction(.editQualification) } label: {
                        Image(systemName: "pencil").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.borderless).controlSize(.regular)
                    .help("Edit version qualification")
                    .accessibilityLabel("Edit version qualification")
                    .disabled(busy || isDemo)
                    Menu {
                        Button("Verify Signature", systemImage: "checkmark.shield") { onAction(.verifySignature) }
                        Menu("Test Execution") {
                            ForEach(linked.filter { $0.profile.clientVersionID == build.id }) { item in
                                Button(item.profile.name) { onAction(.probe(item.profile)) }
                                    .disabled(!item.probeAvailable)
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

    private func profileRow(_ item: VersionLinkedProfile) -> some View {
        let profile = item.profile
        let pending = profile.pendingClientVersion == build.id
        let state = item.state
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
                onAction(.open(profile))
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

    private func qualificationColor(_ status: ClientQualification) -> Color {
        switch status { case .untested: .secondary; case .working: .green; case .failing: .red; case .limited: .orange }
    }
}
