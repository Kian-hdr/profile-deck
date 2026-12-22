import Foundation

struct UsageWindow: Identifiable, Codable, Sendable {
    var id: String
    var usedPercent: Double
    var durationMinutes: Int?
    var resetsAt: Date?
    var bucketName: String?
    var label: String { switch durationMinutes { case 300: "5-hour"; case 10080: "Weekly"; case .some(let n): "\(n)-minute"; case nil: "Usage window" } }
    var usedFraction: Double { usedPercent.isFinite ? min(1, max(0, usedPercent / 100)) : 0 }
    var remaining: Double { max(0, min(100, 100 - usedPercent)) }
    var remainingFraction: Double { usedPercent.isFinite ? 1 - usedFraction : 0 }
}
struct DashboardBillingReading: Codable, Sendable {
    let sourceID: String
    let sourceName: String
    let organization: String
    let observedUnixSeconds: Double
    let creditUSD: Double
    let monthSpendUSD: Double

    var observedAt: Date { Date(timeIntervalSince1970: observedUnixSeconds) }
}
struct APISpendSnapshot: Codable, Sendable {
    var sourceID: String
    var sourceName: String
    var todayUSD: Double?
    var monthUSD: Double?
    var fetchedAt: Date
    var costsThrough: Date?
    var currentDayAvailable: Bool
    var warning: String?
    var currency = "USD"
    var budgetAmountUSD: Double? = nil
    var budgetUsedUSD: Double? = nil
    var dashboardBilling: DashboardBillingReading? = nil
    var budgetKind: String? = nil
    var budgetUnavailableDetail: String? = nil

    var budgetUnavailableReason: String { budgetUnavailableDetail ?? "Monthly budget unavailable" }
    var budgetLabel: String { "Monthly budget" }
    var showsCreditBalance: Bool { budgetKind == "creditBalance" || dashboardBilling != nil }

    /// Explicit connectivity evidence from the independent Costs API.
    var providerConnectionConfirmed: Bool? = nil
    // Legacy cached spend must never be displayed as independent provider evidence.
    var independentCostsSource: Bool? = nil

    private static let maximumCurrentReadingAge: TimeInterval = 15 * 60

    static func isCurrentObservation(_ observed: Date, at date: Date) -> Bool {
        let age = date.timeIntervalSince(observed)
        return age >= 0 && age <= maximumCurrentReadingAge
    }

    private static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func providerCostsFresh(at date: Date) -> Bool {
        independentCostsSource == true && providerConnectionConfirmed == true && Self.isCurrentObservation(fetchedAt, at: date)
    }

    func currentToday(at date: Date) -> Double? {
        guard providerCostsFresh(at: date), currentDayAvailable,
              Self.utcCalendar().isDate(fetchedAt, inSameDayAs: date),
              let costsThrough, costsThrough <= date,
              Self.utcCalendar().isDate(costsThrough, inSameDayAs: date),
              let todayUSD, todayUSD.isFinite else { return nil }
        return todayUSD
    }

    private func currentProviderMonth(at date: Date) -> Double? {
        let calendar = Self.utcCalendar()
        guard providerCostsFresh(at: date), calendar.isDate(fetchedAt, equalTo: date, toGranularity: .month),
              let costsThrough, costsThrough <= date,
              calendar.isDate(costsThrough, equalTo: date, toGranularity: .month),
              let monthUSD, monthUSD.isFinite else { return nil }
        return monthUSD
    }

    var recordedCreditSummary: String? { recordedCreditSummary(at: Date()) }

    func recordedCreditSummary(at date: Date) -> String? {
        guard let reading = dashboardBilling, let amount = currentCredit(at: date) else { return nil }
        let credit = amount.formatted(.currency(code: currency))
        return "\(credit) · Checked \(reading.observedAt.formatted(date: .abbreviated, time: .shortened))"
    }

    /// A dashboard month reading has its own timestamp and is independent of
    /// the Costs API. Never relabel cached snapshots as current month spend.
    func dashboardMonth(at date: Date) -> DashboardBillingReading? {
        guard independentCostsSource == true, let reading = dashboardBilling, reading.sourceID == sourceID,
              reading.sourceName == sourceName, Self.isCurrentObservation(reading.observedAt, at: date),
              Self.utcCalendar().isDate(reading.observedAt, equalTo: date, toGranularity: .month),
              reading.monthSpendUSD.isFinite,
              currentProviderMonth(at: date) == nil || reading.observedAt > fetchedAt else { return nil }
        return reading
    }

    func currentMonth(at date: Date) -> Double? {
        dashboardMonth(at: date)?.monthSpendUSD ?? currentProviderMonth(at: date)
    }

    func currentMonthObservation(at date: Date) -> Date? {
        dashboardMonth(at: date)?.observedAt ?? (currentProviderMonth(at: date) == nil ? nil : fetchedAt)
    }

    /// Credit is a directly observed billing-wallet value, never inferred from
    /// budget or costs. It has a separate refresh lifetime and source.
    func currentCredit(at date: Date) -> Double? {
        guard independentCostsSource == true, let reading = dashboardBilling, reading.sourceID == sourceID,
              reading.sourceName == sourceName, Self.isCurrentObservation(reading.observedAt, at: date),
              reading.creditUSD.isFinite else { return nil }
        return reading.creditUSD
    }

    func currentCreditObservation(at date: Date) -> Date? {
        currentCredit(at: date) == nil ? nil : dashboardBilling?.observedAt
    }

    func currentBudgetUsedPercent(at date: Date) -> Double? {
        guard currentProviderMonth(at: date) != nil else { return nil }
        return budgetUsedPercent
    }

    func currentBudgetSummary(at date: Date) -> String? {
        guard currentProviderMonth(at: date) != nil else { return nil }
        return budgetDollarSummary
    }
    var budgetDollarSummary: String? {
        guard budgetKind == "monthly", let used = budgetUsedUSD, used.isFinite, used >= 0,
              let amount = budgetAmountUSD, amount.isFinite, amount > 0 else { return nil }
        let style = FloatingPointFormatStyle<Double>.Currency(code: currency)
        let remaining = max(0, amount - used).formatted(style)
        return "\(used.formatted(style)) spent · \(remaining) left in budget"
    }
    var budgetUsedPercent: Double? {
        guard budgetKind == "monthly", let amount = budgetAmountUSD, let used = budgetUsedUSD,
              amount.isFinite, amount > 0, used.isFinite else { return nil }
        return min(100, max(0, used / amount * 100))
    }
}
struct SubscriptionCreditSnapshot: Codable, Sendable, Equatable {
    let hasCredits: Bool
    let unlimited: Bool
    let balance: String?

    var display: String {
        if unlimited { return "Unlimited" }
        if let balance { return "\(balance) \(balance == "1" ? "credit" : "credits") left" }
        return hasCredits ? "Balance unavailable" : "0 credits"
    }
}

struct UsageSnapshot: Codable, Sendable {
    var profileID: UUID
    var accountID: String?
    var windows: [UsageWindow] = []
    var observedAt = Date()
    var source = "Native provider"
    var error: String?
    var observedAuthMode: AuthMode?
    var accountLabel: String?
    var planName: String?
    // A separate, account-scoped entitlement. Nil means the service did not verify it.
    var resetCreditsAvailable: Int?
    // Purchased subscription credits are separate from earned rate-limit resets.
    var subscriptionCredits: SubscriptionCreditSnapshot?
    var apiSpend: APISpendSnapshot?
    var resolvedBillingSourceID: String?
    var displayWindows: [UsageWindow] {
        guard observedAuthMode != .apiKey, apiSpend == nil else { return [] }
        return windows.filter { $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) }
    }
    func currentSubscriptionCredits(at now: Date = Date()) -> SubscriptionCreditSnapshot? {
        let age = now.timeIntervalSince(observedAt)
        guard observedAuthMode == .subscription, error == nil, age >= 0, age < 360 else { return nil }
        return subscriptionCredits
    }
    func isFresh(at now: Date = Date()) -> Bool {
        let age=now.timeIntervalSince(observedAt)
        return observedAuthMode != .apiKey && apiSpend == nil && error == nil && age >= 0 && age < 180 && !windows.isEmpty && windows.allSatisfy {
            $0.usedPercent.isFinite && (0...100).contains($0.usedPercent) && ($0.durationMinutes.map { $0 > 0 } ?? true)
        }
    }
}
