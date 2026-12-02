import SwiftUI

struct ManagerUsageView: View {
    let profile: Profile
    let snapshot: UsageSnapshot?

    private var authMode: AuthMode {
        snapshot?.observedAuthMode ?? profile.verifiedAuthMode ?? profile.authMode
    }

    var body: some View {
        if let snapshot, let spend = snapshot.apiSpend {
            apiUsage(spend, snapshot: snapshot)
        } else if let snapshot, !snapshot.windows.isEmpty {
            subscriptionUsage(snapshot)
        } else if authMode == .apiKey {
            Text("API costs unavailable")
                .font(.caption).foregroundStyle(.secondary)
                .help(snapshot?.error ?? "")
        } else if snapshot?.error != nil {
            Text("Usage unavailable").font(.caption).foregroundStyle(.secondary)
                .help(snapshot?.error ?? "")
        }
    }

    private func subscriptionUsage(_ snapshot: UsageSnapshot) -> some View {
        let fresh = snapshot.error == nil && snapshot.isFresh()
        return VStack(alignment: .leading, spacing: 9) {
            if snapshot.windows.count == 1, let window = snapshot.windows.first {
                meter(window, fresh: fresh)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 18, alignment: .top)], spacing: 11) {
                    ForEach(snapshot.windows) { meter($0, fresh: fresh) }
                }
            }
            HStack {
                if let plan = snapshot.planName {
                    Text("ChatGPT \(PlanDisplayName.format(plan))")
                }
                Spacer()
                Text("\(fresh ? "Updated" : "Cached") \(snapshot.observedAt.formatted(date: .abbreviated, time: .shortened))")
            }
            .font(.caption2).foregroundStyle(.secondary)
            .help(snapshot.error ?? snapshot.source)
        }
    }

    private func meter(_ window: UsageWindow, fresh: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                let bucket = window.bucketName ?? (window.id.hasPrefix("codex:") ? "Codex" : nil)
                Text(bucket.map { "\($0) · \(window.label)" } ?? window.label)
                    .lineLimit(1)
                Spacer()
                if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                    Text("\(Int(window.usedPercent.rounded()))% used").monospacedDigit()
                } else {
                    Text("Unavailable")
                }
            }
            .font(.caption.weight(.medium))
            if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                AllowanceMeter(window: window, isFresh: fresh)
            }
            if let reset = window.resetsAt {
                Text("Resets \(reset.formatted(.dateTime.month().day().hour().minute().timeZone()))")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private func apiUsage(_ spend: APISpendSnapshot, snapshot: UsageSnapshot) -> some View {
        let dashboardMonth = spend.dashboardMonth(at: Date())
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                cost("Today", value: spend.currentDayAvailable ? spend.todayUSD : nil, currency: spend.currency)
                cost("This month", value: dashboardMonth?.monthSpendUSD ?? spend.monthUSD, currency: spend.currency)
                Spacer()
                Text(spend.sourceName).foregroundStyle(.secondary).lineLimit(1)
            }
            .font(.caption)
            APIUsageMeter(spend: spend, isFresh: snapshot.error == nil && spend.warning == nil)
            Text("Organization spend · Updated \((dashboardMonth?.observedAt ?? spend.fetchedAt).formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2).foregroundStyle(.secondary)
                .help(spend.warning ?? snapshot.error ?? snapshot.source)
        }
    }

    private func cost(_ label: String, value: Double?, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).foregroundStyle(.secondary)
            Text(value.flatMap { $0.isFinite ? $0.formatted(.currency(code: currency)) : nil } ?? "Unavailable")
                .fontWeight(.semibold).monospacedDigit()
        }
    }
}
