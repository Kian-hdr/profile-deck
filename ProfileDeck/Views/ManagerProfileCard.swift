import SwiftUI

/// The card owns presentation and emits actions to the manager scene. Selection,
/// confirmation sheets, reordering and profile lifecycle stay in RootView.
enum ManagerProfileCardAction {
    case select, activate, restart, edit, quit, remove
    case move(Int)
}

struct ManagerProfileCard: View {
    let profile: Profile
    let snapshot: UsageSnapshot?
    let state: ProcessState?
    let versionLabel: String?
    let billingConnected: Bool
    let selected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onAction: (ManagerProfileCardAction) -> Void

    private var running: Bool { state == .open }
    private var transitioning: Bool { state?.isTransitioning == true }
    private var pendingRestart: Bool { running && profile.pendingClientVersion != nil }
    private var hasDetailedUsage: Bool {
        let isAPI = (snapshot?.observedAuthMode ?? profile.verifiedAuthMode ?? profile.authMode) == .apiKey
        return isAPI || snapshot?.apiSpend != nil || !(snapshot?.displayWindows.isEmpty ?? true)
    }
    private var actionTitle: String { pendingRestart ? "Restart" : running ? "Switch To" : "Open" }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    ManagerProfileAvatar(profile: profile)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(profile.name).font(.headline).lineLimit(1)
                        HStack(spacing: 7) {
                            processStatus(state)
                            if let version = versionLabel {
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
                        Button { onAction(.edit) } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .medium))
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.borderless)
                        .disabled(state == .closing)
                        .help("Edit \(profile.name)")
                        .accessibilityLabel("Edit \(profile.name)")
                        if running || state == .closing {
                            Button { onAction(.quit) } label: {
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
                            if pendingRestart { onAction(.restart) } else { onAction(.activate) }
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
                    ManagerUsageView(profile: profile, snapshot: snapshot, billingConnected: billingConnected)
                        .padding(.leading, 46)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !transitioning { onAction(.activate) }
        }
        .onTapGesture {
            onAction(.select)
        }
        .accessibilityHint(transitioning ? "" : "Drag to change order. Double-click to open this profile.")
        .accessibilityAction(named: Text("Move Up")) { onAction(.move(-1)) }
        .accessibilityAction(named: Text("Move Down")) { onAction(.move(1)) }
        .accessibilityAction(named: Text(actionTitle)) {
            if !transitioning {
                if pendingRestart { onAction(.restart) } else { onAction(.activate) }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(running ? "Switch to Profile" : "Open Profile") { onAction(.activate) }
                .disabled(transitioning)
            Button("Edit Profile…") { onAction(.edit) }
                .disabled(state == .closing)
            if running {
                Button("Quit Profile…") { onAction(.quit) }
            }
            Divider()
            Button("Move Up", systemImage: "arrow.up") { onAction(.move(-1)) }
                .disabled(!canMoveUp)
            Button("Move Down", systemImage: "arrow.down") { onAction(.move(1)) }
                .disabled(!canMoveDown)
            Divider()
            Button("Remove Registration…", role: .destructive) { onAction(.remove) }
                .disabled(transitioning)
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

}
