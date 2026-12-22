import SwiftUI

enum MenuProfileCardLayout {
    static let titleHeight: CGFloat = 17
    static let meterHeight: CGFloat = 30
    static let detailHeight: CGFloat = 14
    static let resetCreditHeight: CGFloat = 25
    static let verticalPadding: CGFloat = 20
    static let contentSpacing: CGFloat = 5
    static let noUsageHeight: CGFloat = 48

    static func meterRows(showsUsage: Bool, hasAPISpend: Bool, windowCount: Int) -> Int {
        guard showsUsage else { return 0 }
        return hasAPISpend ? 1 : max(1, windowCount)
    }

    static func minimumHeight(meterRows: Int, hasResetCredit: Bool = false) -> CGFloat {
        guard meterRows > 0 else { return noUsageHeight }
        return verticalPadding + titleHeight + contentSpacing
            + CGFloat(meterRows) * meterHeight + contentSpacing + detailHeight
            + (hasResetCredit ? resetCreditHeight : 0)
    }
}

struct MenuProfileRow: View {
    var profile: Profile
    var status: String
    var detail: String
    var showsUsage: Bool
    var spend: APISpendSnapshot?
    var apiFresh: Bool
    var meters: [UsageWindow]
    var fresh: Bool
    var resetCreditStatus: String?
    var instanceState: ProcessState
    var selected: Bool
    var height: CGFloat
    var activate: () -> Void
    @State private var hovering = false
    private var action: String {
        if instanceState.isTransitioning { return instanceState.rawValue }
        return instanceState == .open ? "Focus" : "Open"
    }
    var body: some View {
        Button(action: activate) {
            HStack(alignment: .top, spacing: 10) {
                ProfileGlyph(profile: profile).font(.title3).frame(width: 24)
                    .opacity(instanceState == .closed ? 0.58 : 1)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Text(short(profile.name)).font(.body.weight(.semibold)).lineLimit(1)
                        if profile.favorite { Image(systemName: "star.fill").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true) }
                        Spacer(minLength: 4)
                        Text(action).font(.caption).foregroundStyle(.secondary)
                        if instanceState == .closing {
                            ProgressView().controlSize(.mini).accessibilityHidden(true)
                        } else {
                            Image(systemName: "arrow.up.right").font(.caption2).foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                    }
                    .opacity(instanceState == .closed ? 0.58 : 1)
                    if showsUsage {
                        VStack(alignment: .leading, spacing: 0) {
                            if let spend {
                                APIUsageMeter(spend: spend, isFresh: apiFresh && spend.warning == nil && Date().timeIntervalSince(spend.fetchedAt) < 900)
                                    .frame(minHeight: MenuProfileCardLayout.meterHeight, alignment: .top)
                            } else if meters.isEmpty {
                                Text(status).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                                    .frame(minHeight: MenuProfileCardLayout.meterHeight, alignment: .top)
                            } else {
                                ForEach(meters) { meter in
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack(spacing: 4) {
                                            Text(meterTitle(meter)).lineLimit(1)
                                            Spacer(minLength: 4)
                                            if let reset = meter.resetsAt {
                                                Text(reset > Date() ? "Resets " + reset.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)) : "Reset pending")
                                                    .lineLimit(1).fixedSize()
                                            }
                                        }.font(.caption2).foregroundStyle(.secondary)
                                        AllowanceMeter(window: meter, isFresh: fresh)
                                    }
                                    .frame(minHeight: MenuProfileCardLayout.meterHeight, alignment: .top)
                                }
                            }
                        }
                        Text(spend == nil ? detail : status + " · " + detail)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        if let resetCreditStatus {
                            HStack(spacing: 5) {
                                Image(systemName: "ticket.fill")
                                    .foregroundStyle(.tint)
                                    .accessibilityHidden(true)
                                Text(resetCreditStatus)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.22), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.7), lineWidth: 1))
                            .help("Earned account reset credits are separate from the timed usage-window reset above. Profile Deck never redeems them automatically.")
                        }
                    }
                }
            }
            .padding(10)
            .frame(minHeight: height, alignment: .top)
            .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(hovering || selected ? ProfileHighlight.fill : .clear, in: RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
        .disabled(instanceState.isTransitioning)
        .accessibilityLabel("\(action) \(profile.name)")
        .accessibilityValue((instanceState == .closed ? "Closed native instance. " : "") + accessibilitySummary)
        .help("\(profile.name) · \(profile.observedAccount ?? profile.authMode.rawValue)\n\(status)\n\(detail)")
    }
    private var accessibilitySummary: String {
        var values = [status]
        if let spend {
            if spend.showsCreditBalance {
                values.append("Credit balance: " + (spend.recordedCreditSummary ?? "Unavailable"))
            }
            if let percent = spend.currentBudgetUsedPercent(at: Date()) {
                values.append("\(spend.budgetLabel): \(Int(percent.rounded())) percent used")
                if let dollars = spend.currentBudgetSummary(at: Date()) { values.append(dollars) }
            } else if !spend.showsCreditBalance || spend.budgetKind == "monthly" {
                values.append(spend.budgetUnavailableReason)
            }
        }
        values += meters.map { "\(meterTitle($0)): \(Int($0.remaining.rounded())) percent left" }
        if let resetCreditStatus { values.append(resetCreditStatus) }
        return (values + [detail]).joined(separator: ". ")
    }
    private func meterTitle(_ window: UsageWindow) -> String {
        let name = window.bucketName ?? (window.id.hasPrefix("codex:") ? "Codex" : "")
        return name.isEmpty ? window.label : window.label + " · " + name
    }
    private func short(_ value: String) -> String { value.count > 30 ? String(value.prefix(27)) + "…" : value }
}
