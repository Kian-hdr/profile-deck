import SwiftUI

struct ManagerUsageView: View {
    let profile: Profile
    let snapshot: UsageSnapshot?

    private var authMode: AuthMode { snapshot?.observedAuthMode ?? profile.verifiedAuthMode ?? profile.authMode }

    var body: some View {
        if let snapshot, let spend = snapshot.apiSpend {
            apiUsage(spend, snapshot: snapshot)
        } else if let snapshot, !snapshot.windows.isEmpty {
            subscriptionUsage(snapshot)
        } else if authMode == .apiKey || snapshot?.error != nil {
            Label(authMode == .apiKey ? "API costs unavailable" : "Usage unavailable", systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary).help(snapshot?.error ?? "")
        }
    }

    private func subscriptionUsage(_ snapshot: UsageSnapshot) -> some View {
        let fresh = snapshot.error == nil && snapshot.isFresh()
        return VStack(alignment: .leading, spacing: 10) {
            if snapshot.windows.count == 1, let window = snapshot.windows.first {
                meter(window, fresh: fresh)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 18, alignment: .top)], spacing: 12) {
                    ForEach(snapshot.windows) { meter($0, fresh: fresh) }
                }
            }
            HStack {
                if let plan = snapshot.planName { Text("ChatGPT \(PlanDisplayName.format(plan))") }
                Spacer()
                Text("\(fresh ? "Updated" : "Cached") \(snapshot.observedAt.formatted(date: .abbreviated, time: .shortened))")
            }
            .font(.caption2).foregroundStyle(.secondary)
            .help(snapshot.error ?? snapshot.source)
        }
    }

    private func meter(_ window: UsageWindow, fresh: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                let bucket = window.bucketName ?? (window.id.hasPrefix("codex:") ? "Codex" : nil)
                Text(bucket.map { "\($0) · \(window.label)" } ?? window.label)
                    .font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                    Text("\(Int(window.usedPercent.rounded()))% used").monospacedDigit().font(.caption)
                } else { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
            }
            if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                ProgressView(value: window.usedFraction)
                    .progressViewStyle(.linear)
                    .tint(UsageMeterTint.forUsedPercent(window.usedPercent).color)
                    .accessibilityLabel("\(window.label) usage consumed\(fresh ? "" : ", cached reading")")
                    .accessibilityValue("\(Int(window.usedPercent.rounded())) percent")
            }
            if let reset = window.resetsAt {
                Text("Resets \(reset.formatted(.dateTime.month().day().hour().minute().timeZone()))")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func apiUsage(_ spend: APISpendSnapshot, snapshot: UsageSnapshot) -> some View {
        let dashboardMonth = spend.dashboardMonth(at: Date())
        let fresh = snapshot.error == nil && spend.warning == nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 20) {
                cost("Today", value: spend.currentDayAvailable ? spend.todayUSD : nil, currency: spend.currency)
                Divider().frame(height: 32)
                cost("This month", value: dashboardMonth?.monthSpendUSD ?? spend.monthUSD, currency: spend.currency)
                if spend.showsCreditBalance {
                    Divider().frame(height: 32)
                    cost("Credit balance", value: spend.dashboardBilling?.creditUSD, currency: spend.currency)
                }
                Spacer(minLength: 0)
            }
            if !spend.showsCreditBalance { APIUsageMeter(spend: spend, isFresh: fresh) }
            else if spend.budgetKind == "monthly", let percent = spend.budgetUsedPercent {
                HStack { Text(spend.budgetLabel); Spacer(); Text("\(Int(percent.rounded()))% used").monospacedDigit() }.font(.caption)
                ProgressView(value: percent / 100).tint(UsageMeterTint.forUsedPercent(percent).color)
                if let summary = spend.budgetDollarSummary { Text(summary).font(.caption2).foregroundStyle(.secondary) }
            }
            if let dashboard = spend.dashboardBilling {
                Text("Balance checked \(dashboard.observedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HStack {
                Text("Spend updated \((dashboardMonth?.observedAt ?? spend.fetchedAt).formatted(date: .abbreviated, time: .shortened))")
                Spacer()
                if spend.sourceName != profile.name { Text(spend.sourceName).lineLimit(1) }
            }
                .font(.caption2).foregroundStyle(.secondary)
                .help(spend.warning ?? snapshot.error ?? snapshot.source)
        }
    }

    private func cost(_ label: String, value: Double?, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.flatMap { $0.isFinite ? $0.formatted(.currency(code: currency)) : nil } ?? "Unavailable")
                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
    }
}
