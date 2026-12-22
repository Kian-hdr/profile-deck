import Foundation

/// Short-lived read-only account and billing observations are independent of
/// the native client's process lifecycle. Organization reads retain the exact
/// profile-specific credential and observation semantics.
struct NativeUsageReader: Sendable {
    private let billing = OpenAIOrganizationBilling()

    func read(profile: Profile) async -> UsageSnapshot {
        // Organization cost reporting is explicitly configured per profile and
        // can refresh even when the native client is closed. It cannot verify a
        // Codex login, and no external billing cache or name matching is used.
        if (profile.verifiedAuthMode ?? profile.authMode) == .apiKey {
            return await readOrganizationCosts(profile: profile, initial: UsageSnapshot(profileID: profile.id))
        }
        let rpc = ProviderRPC(profile: profile, purpose: .accountUsage)
        var snapshot = UsageSnapshot(profileID: profile.id, source: "OpenAI account reader")
        do {
            let account = try await rpc.call(method: "account/read", params: .object(["refreshToken": .bool(false)]))
            switch account["account"]["type"].string {
            case "chatgpt":
                snapshot.observedAuthMode = .subscription
                snapshot.accountLabel = account["account"]["email"].string
                snapshot.planName = account["account"]["planType"].string
                let rates = try await rpc.call(method: "account/rateLimits/read")
                snapshot = try UsageParser.subscription(profileID: profile.id, account: account, rates: rates)
                await rpc.close()
            case "apiKey":
                snapshot.observedAuthMode = .apiKey
                await rpc.close()
                return await readOrganizationCosts(profile: profile, initial: snapshot)
            default:
                throw DeckError.message("Sign in through this profile's native window to read account usage.")
            }
        } catch {
            await rpc.close()
            snapshot.error = error.localizedDescription
        }
        return snapshot
    }

    private func readOrganizationCosts(profile: Profile, initial: UsageSnapshot) async -> UsageSnapshot {
        var snapshot = initial
        snapshot.source = "OpenAI organization Costs API"
        do {
            snapshot.apiSpend = try await billing.read(profileID: profile.id, sourceName: profile.name)
            snapshot.resolvedBillingSourceID = snapshot.apiSpend?.sourceID
            if snapshot.apiSpend?.providerConnectionConfirmed == false {
                snapshot.source = "OpenAI organization billing dashboard observation"
            }
        } catch {
            snapshot.error = error.localizedDescription
        }
        return snapshot
    }
}
