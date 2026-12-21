import SwiftUI

struct ManagerUsageView: View {
    let profile: Profile
    let snapshot: UsageSnapshot?
    let billingConnected: Bool

    private var authMode: AuthMode { snapshot?.observedAuthMode ?? profile.verifiedAuthMode ?? profile.authMode }

    var body: some View {
        if authMode == .apiKey {
            if let snapshot, let spend = snapshot.apiSpend, spend.independentCostsSource == true {
                apiUsage(spend, snapshot: snapshot)
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    apiMetrics(today: nil, month: nil, credit: nil, currency: "USD")
                    billingConnectionStatus(snapshot)
                }
            }
        } else if let snapshot, !snapshot.displayWindows.isEmpty {
            subscriptionUsage(snapshot)
        } else if snapshot?.error != nil {
            Label("Usage unavailable", systemImage: "clock")
                .font(.caption).foregroundStyle(.secondary).help(snapshot?.error ?? "")
        }
    }

    private func subscriptionUsage(_ snapshot: UsageSnapshot) -> some View {
        let fresh = snapshot.error == nil && snapshot.isFresh()
        return VStack(alignment: .leading, spacing: 10) {
            if snapshot.displayWindows.count == 1, let window = snapshot.displayWindows.first {
                meter(window, fresh: fresh)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 18, alignment: .top)], spacing: 12) {
                    ForEach(snapshot.displayWindows) { meter($0, fresh: fresh) }
                }
            }
            if let credits = snapshot.currentSubscriptionCredits() {
                HStack {
                    Text("Credits").font(.subheadline.weight(.medium))
                    Spacer()
                    Text(credits.display).monospacedDigit().font(.caption)
                }
                .help("Provider-reported Codex subscription credit balance.")
            }
            if let count = snapshot.resetCreditsAvailable, count > 0,
               fresh || ResetCreditStatus.label(profile: profile, usage: [snapshot]) != nil {
                HStack {
                    Text("Usage resets").font(.subheadline.weight(.medium))
                    Spacer()
                    Text("\(count) available").monospacedDigit().font(.caption)
                }
                .help("Earned usage-reset credits are separate from purchased subscription credits.")
            }
            HStack {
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
                    Text("\(Int(window.remaining.rounded()))% left").monospacedDigit().font(.caption)
                } else { Text("Unavailable").font(.caption).foregroundStyle(.secondary) }
            }
            if window.usedPercent.isFinite, (0...100).contains(window.usedPercent) {
                ProgressView(value: window.remainingFraction)
                    .progressViewStyle(.linear)
                    .tint(UsageMeterTint.forUsedPercent(window.usedPercent).color)
                    .accessibilityLabel("\(window.label) allowance remaining\(fresh ? "" : ", cached reading")")
                    .accessibilityValue("\(Int(window.remaining.rounded())) percent left")
            }
            if let reset = window.resetsAt {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let countdown = DeckLogic.resetDescription(window, now: context.date)
                    Text(countdown)
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        .help("Scheduled reset: \(reset.formatted(.dateTime.month().day().hour().minute().timeZone()))")
                        .accessibilityLabel(countdown)
                        .accessibilityHint("Scheduled reset: \(reset.formatted(.dateTime.month().day().hour().minute().timeZone()))")
                }
            }
        }
    }

    private func apiUsage(_ spend: APISpendSnapshot, snapshot: UsageSnapshot) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let today = billingConnected ? spend.currentToday(at: now) : nil
            let dashboardMonth = spend.dashboardMonth(at: now)
            let month = billingConnected ? spend.currentMonth(at: now) : dashboardMonth?.monthSpendUSD
            let credit = spend.currentCredit(at: now)
            VStack(alignment: .leading, spacing: 8) {
                apiMetrics(today: today, month: month, credit: credit, currency: spend.currency)

                if billingConnected, spend.budgetKind == "monthly", let percent = spend.currentBudgetUsedPercent(at: now) {
                    HStack {
                        Text(spend.budgetLabel)
                        Spacer()
                        Text("\(Int(percent.rounded()))% used").monospacedDigit()
                    }.font(.caption)
                    ProgressView(value: percent / 100).tint(UsageMeterTint.forUsedPercent(percent).color)
                    if let summary = spend.currentBudgetSummary(at: now) {
                        Text(summary).font(.caption2).foregroundStyle(.secondary)
                    }
                }

                if !billingConnected || today == nil || month == nil {
                    billingConnectionStatus(snapshot, partial: today != nil || month != nil)
                }

                if credit == nil {
                    Text("Credit balance requires a current billing dashboard reading.")
                        .font(.caption2).foregroundStyle(.secondary)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        billingTimestamps(spend, now: now)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 3) {
                        billingTimestamps(spend, now: now)
                    }
                }
                .font(.caption2).foregroundStyle(.secondary)
                .help(spend.warning ?? snapshot.error ?? snapshot.source)
            }
        }
    }

    private func billingConnectionStatus(_ snapshot: UsageSnapshot?, partial: Bool = false) -> some View {
        Text(billingConnected
             ? (partial ? "Some OpenAI costs unavailable" : "Current OpenAI costs unavailable")
             : "Connect OpenAI billing in Edit for automatic cost updates")
            .font(.caption2).foregroundStyle(.secondary)
            .help(billingConnected
                  ? (snapshot?.error ?? "OpenAI has not provided a current verified reading.")
                  : "Connect an organization admin key to read OpenAI Costs directly.")
    }

    private func apiMetrics(today: Double?, month: Double?, credit: Double?, currency: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            cost("Today (UTC)", value: today, currency: currency)
            cost("This month (UTC)", value: month, currency: currency)
            cost("Credit balance", value: credit, currency: currency)
        }
    }

    @ViewBuilder
    private func billingTimestamps(_ spend: APISpendSnapshot, now: Date) -> some View {
        let dashboardMonth = spend.dashboardMonth(at: now)
        let monthTime = billingConnected ? spend.currentMonthObservation(at: now) : dashboardMonth?.observedAt
        let walletTime = spend.currentCreditObservation(at: now)
        if let monthTime {
            if dashboardMonth?.observedAt == monthTime, walletTime == monthTime {
                Text("Billing dashboard checked \(monthTime.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("\(dashboardMonth?.observedAt == monthTime ? "Dashboard spend checked" : "OpenAI costs checked") \(monthTime.formatted(date: .abbreviated, time: .shortened))")
            }
        }
        if let walletTime, !(monthTime == walletTime && dashboardMonth?.observedAt == walletTime) {
            Text("Wallet checked \(walletTime.formatted(date: .abbreviated, time: .shortened))")
        }
        if monthTime == nil && walletTime == nil {
            if let reading = spend.dashboardBilling {
                Text("Last billing dashboard check \(reading.observedAt.formatted(date: .abbreviated, time: .shortened))")
            } else if billingConnected {
                Text("Last OpenAI costs check \(spend.fetchedAt.formatted(date: .abbreviated, time: .shortened))")
            }
        }
    }

    private func cost(_ label: String, value: Double?, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value.flatMap { $0.isFinite ? $0.formatted(.currency(code: currency)) : nil } ?? "Unavailable")
                .font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(value == nil ? Color.secondary : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
