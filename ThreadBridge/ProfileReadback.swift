import Foundation

// Registry values are persisted private data. Expose only fields needed to
// operate the app. In particular, never return profile folders, account IDs,
// credential identifiers, provider error text, or arbitrary registry JSON.
private func profileRow(_ id: UUID, in document: [String: Any]) throws -> [String: Any] {
    guard let rows = document["profiles"] as? [[String: Any]], let row = rows.first(where: {
        ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == id
    }) else { throw BridgeError.unknownProfile }
    return row
}

private func savedDate(_ raw: Any?) -> Date? {
    guard let seconds = safeNumber(raw), abs(seconds) < 1e11 else { return nil }
    return Date(timeIntervalSinceReferenceDate: seconds)
}

func safeUsage(profile: ProfileRecord, document: [String: Any], now: Date = Date()) -> [String: Any] {
    guard let id = profile.id,
          let snapshots = document["usage"] as? [[String: Any]],
          let snapshot = snapshots.filter({ ($0["profileID"] as? String).flatMap(UUID.init(uuidString:)) == id })
            .max(by: { (savedDate($0["observedAt"]) ?? .distantPast) < (savedDate($1["observedAt"]) ?? .distantPast) }),
          let observedAt = savedDate(snapshot["observedAt"]), observedAt <= now else { return ["availability": "not_observed"] }
    let formatter = ISO8601DateFormatter()
    let observedAge = now.timeIntervalSince(observedAt)
    var result: [String: Any] = ["observedAt": formatter.string(from: observedAt), "observationAgeSeconds": Int(observedAge)]
    if let spend = snapshot["apiSpend"] as? [String: Any] {
        let sourceID = "openai-costs:\(id.uuidString.lowercased())"
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let independent = spend["sourceID"] as? String == sourceID && safeBool(spend["independentCostsSource"]) == true
        let connected = independent && safeBool(spend["providerConnectionConfirmed"]) == true
        let fetchedAt = savedDate(spend["fetchedAt"])
        let through = savedDate(spend["costsThrough"])
        let providerFresh = connected && fetchedAt.map { $0 <= now && now.timeIntervalSince($0) <= 900 } == true
        let sameDay = fetchedAt.map { utc.isDate($0, inSameDayAs: now) } == true && through.map { $0 <= now && utc.isDate($0, inSameDayAs: now) } == true
        let sameMonth = fetchedAt.map { utc.isDate($0, equalTo: now, toGranularity: .month) } == true && through.map { $0 <= now && utc.isDate($0, equalTo: now, toGranularity: .month) } == true
        var month: Double? = providerFresh && sameMonth ? safeNumber(spend["monthUSD"]) : nil
        var credit: Double?
        var monthObservation = month == nil ? nil : fetchedAt
        var creditObservation: Date?
        if independent, let reading = spend["dashboardBilling"] as? [String: Any], reading["sourceID"] as? String == sourceID,
           let sourceName = spend["sourceName"] as? String, reading["sourceName"] as? String == sourceName,
           let seconds = safeNumber(reading["observedUnixSeconds"]), seconds >= 0 {
            let date = Date(timeIntervalSince1970: seconds)
            if date <= now && now.timeIntervalSince(date) <= 900 {
                credit = safeNumber(reading["creditUSD"])
                if credit != nil { creditObservation = date }
                if utc.isDate(date, equalTo: now, toGranularity: .month), month == nil || date > (fetchedAt ?? .distantPast),
                   let dashboardMonth = safeNumber(reading["monthSpendUSD"]) { month = dashboardMonth; monthObservation = date }
            }
        }
        var metrics: [String: Any] = ["providerConnectionConfirmed": connected, "todayUSD": NSNull(), "monthUSD": NSNull(), "creditUSD": NSNull(), "currency": "USD"]
        if providerFresh && sameDay && safeBool(spend["currentDayAvailable"]) == true, let today = safeNumber(spend["todayUSD"]) { metrics["todayUSD"] = today }
        if let month { metrics["monthUSD"] = month }
        if let credit { metrics["creditUSD"] = credit }
        if let monthObservation { metrics["monthObservedAt"] = formatter.string(from: monthObservation) }
        if let creditObservation { metrics["creditObservedAt"] = formatter.string(from: creditObservation) }
        result["apiBilling"] = metrics
        result["source"] = independent ? "Independent OpenAI billing observation" : "Unverified historical API observation"
        result["availability"] = metrics["todayUSD"] is Double || month != nil || credit != nil ? "observed" : "unavailable_or_stale"
    } else if snapshot["observedAuthMode"] as? String == "API key" || (try? profileRow(id, in: document)["authMode"] as? String) == "API key" {
        result["source"] = "No saved independent API billing observation"
        result["availability"] = "not_observed"
    } else if let windows = snapshot["windows"] as? [[String: Any]] {
        let validWindows: [[String: Any]] = windows.compactMap { window in
            guard let used = safeNumber(window["usedPercent"]), (0...100).contains(used) else { return nil }
            var item: [String: Any] = ["usedPercent": used, "remainingPercent": 100 - used]
            if let duration = safeNumber(window["durationMinutes"]), duration > 0 { item["durationMinutes"] = duration }
            if let resets = savedDate(window["resetsAt"]) { item["resetsAt"] = formatter.string(from: resets) }
            return item
        }
        let fresh = observedAge < 180 && (snapshot["error"] == nil || snapshot["error"] is NSNull) && !validWindows.isEmpty
        result["source"] = "Saved native subscription observation"
        result["availability"] = fresh ? "observed" : "unavailable_or_stale"
        result["usageWindows"] = fresh ? validWindows : []
        if fresh, let credits = safeNumber(snapshot["resetCreditsAvailable"]), credits >= 0 { result["resetCreditsAvailable"] = credits }
        if fresh, let credits = snapshot["subscriptionCredits"] as? [String: Any],
           let hasCredits = safeBool(credits["hasCredits"]), let unlimited = safeBool(credits["unlimited"]) {
            var observed: [String: Any] = ["hasCredits": hasCredits, "unlimited": unlimited]
            if let balance = credits["balance"] as? String, balance.utf8.count <= 64,
               balance.range(of: #"^[0-9]+(?:\.[0-9]+)?$"#, options: .regularExpression) != nil {
                observed["balance"] = balance
            }
            result["subscriptionCredits"] = observed
        }
    } else {
        result["availability"] = "not_observed"
    }
    return result
}

func safeProfile(_ profile: ProfileRecord, document: [String: Any]) throws -> [String: Any] {
    guard let id = profile.id else { throw BridgeError.unknownProfile }
    let row = try profileRow(id, in: document)
    var result: [String: Any] = ["profileId": id.uuidString.lowercased(), "name": profile.name]
    if let color = row["color"] as? String, ["blue", "green", "orange", "purple", "pink", "gray"].contains(color) { result["color"] = color }
    if let mode = row["authMode"] as? String, ["ChatGPT", "API key"].contains(mode) { result["authMode"] = mode }
    if let order = safeNumber(row["manualOrder"]), order.rounded() == order { result["manualOrder"] = order }
    let assignedID = row["clientVersionID"] as? String
    result["clientVersionID"] = assignedID ?? NSNull() as Any
    result["versionSelection"] = assignedID == nil ? "Latest" : "Retained version"
    result["pendingClientVersion"] = row["pendingClientVersion"] as? String ?? NSNull() as Any
    for field in profileEditBooleanFields {
        if let value = safeBool(row[field.parameter]) { result[field.parameter] = value }
        else if ["automaticSharing", "showMenuUsage"].contains(field.parameter) { result[field.parameter] = true }
    }
    if let billing = safeUsage(profile: profile, document: document)["apiBilling"] as? [String: Any],
       let connected = billing["providerConnectionConfirmed"] as? Bool {
        result["billingConnectionPreviouslyConfirmed"] = connected
    }
    return result
}

func safeSettings(_ document: [String: Any]) -> [String: Any] {
    let settings = document["settings"] as? [String: Any] ?? [:]
    var result: [String: Any] = [:]
    for field in settingsBooleanFields {
        if let value = safeBool(settings[field.parameter]) { result[field.parameter] = value }
    }
    for field in settingsNumberFields {
        if let value = safeNumber(settings[field.parameter]) { result[field.parameter] = value }
    }
    if let appearance = settings["appearance"] as? String, ["System", "Light", "Dark"].contains(appearance) { result["appearance"] = appearance }
    if let enabled = safeBool(settings["launchAtLogin"]) { result["launchAtLoginPreference"] = enabled }
    for key in ["shortcutKeyCode", "shortcutModifiers"] { if let value = safeNumber(settings[key]) { result[key] = value } }
    if let enabled = safeBool(settings["notificationsEnabled"]) { result["notificationsEnabledPreference"] = enabled }
    return result
}
