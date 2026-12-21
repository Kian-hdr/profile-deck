import Foundation
import Security

/// Independent organization costs reader. Credentials are supplied by the user
/// for one profile and remain in this application's Keychain; they are never
/// inferred from a Codex login, a project key, or another application's cache.
actor OpenAIOrganizationBilling {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let transport: Transport
    private let observations: OpenAIBillingObservationStore
    private let credentialLoader: @Sendable (UUID) throws -> String
    private static let service = "space.exlumina.profiledeck.openai-organization-costs"

    init() {
        self.transport = Self.request
        self.observations = OpenAIBillingObservationStore()
        self.credentialLoader = { try Self.credential(profileID: $0) }
    }
    init(transport: @escaping Transport, observations: OpenAIBillingObservationStore = OpenAIBillingObservationStore(),
         credentialLoader: (@Sendable (UUID) throws -> String)? = nil) {
        self.transport = transport
        self.observations = observations
        self.credentialLoader = credentialLoader ?? { try Self.credential(profileID: $0) }
    }

    static func sourceID(profileID: UUID) -> String { "openai-costs:\(profileID.uuidString.lowercased())" }

    nonisolated static func hasCredential(profileID: UUID) -> Bool {
        var query = keychainQuery(profileID: profileID)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    nonisolated static func connect(profileID: UUID, sourceName: String, key: String) async throws -> APISpendSnapshot {
        let cleanKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A successful, read-only Costs request proves that the supplied
        // credential grants organization-cost access before replacing anything.
        let verified = try await OpenAIOrganizationBilling().read(profileID: profileID, sourceName: sourceName, key: cleanKey)
        try storeCredential(profileID: profileID, key: cleanKey)
        return verified
    }

    nonisolated static func removeCredential(profileID: UUID) throws {
        let status = SecItemDelete(keychainQuery(profileID: profileID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw DeckError.message("The billing credential could not be removed from Keychain.")
        }
    }

    func read(profileID: UUID, sourceName: String, now: Date = Date()) async throws -> APISpendSnapshot {
        do {
            return try await read(profileID: profileID, sourceName: sourceName, key: credentialLoader(profileID), now: now)
        } catch {
            // The wallet and month-to-date observation do not depend on a
            // Costs API credential. Do not imply that either supplies today's spend.
            guard let reading = observations.read(profileID: profileID, sourceName: sourceName, now: now) else { throw error }
            return APISpendSnapshot(sourceID: Self.sourceID(profileID: profileID), sourceName: sourceName,
                todayUSD: nil, monthUSD: nil, fetchedAt: reading.observedAt, costsThrough: nil,
                currentDayAvailable: false, warning: error.localizedDescription,
                dashboardBilling: reading, budgetKind: "creditBalance",
                providerConnectionConfirmed: false, independentCostsSource: true)
        }
    }

    // Injectable transport supports exercising the documented endpoint with
    // fictional keys and amounts without accessing a real account or Keychain.
    func read(profileID: UUID, sourceName: String, key: String, now: Date = Date()) async throws -> APISpendSnapshot {
        guard !key.isEmpty, key.utf8.count <= 1024,
              !key.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            throw DeckError.message("Supply an OpenAI organization Admin API key with costs access.")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.dateInterval(of: .month, for: now)!.start
        let today = calendar.startOfDay(for: now)
        let queryStart = Int64(start.timeIntervalSince1970)
        let queryEnd = Int64(now.timeIntervalSince1970.rounded(.up))
        var page: String?
        var cursors = Set<String>()
        var daily = [Date: Double]()
        var through: Date?
        for _ in 0..<32 {
            var components = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            components.queryItems = [URLQueryItem(name: "start_time", value: String(queryStart)),
                                     URLQueryItem(name: "end_time", value: String(queryEnd)),
                                     URLQueryItem(name: "bucket_width", value: "1d"),
                                     URLQueryItem(name: "limit", value: "31")]
            if let page { components.queryItems?.append(URLQueryItem(name: "page", value: page)) }
            var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await transport(request)
            guard let http = response as? HTTPURLResponse,
                  http.url?.scheme == "https", http.url?.host == "api.openai.com" else {
                throw DeckError.message("OpenAI returned an invalid Costs API response.")
            }
            guard http.statusCode == 200 else {
                switch http.statusCode {
                case 401, 403: throw DeckError.message("The organization Admin API key was rejected or does not have costs access.")
                case 429: throw DeckError.message("OpenAI has rate-limited Costs API reporting. Try again later.")
                default: throw DeckError.message("OpenAI Costs API returned HTTP \(http.statusCode).")
                }
            }
            guard data.count <= 4_194_304 else { throw DeckError.message("OpenAI returned an oversized Costs API response.") }
            let decoded: Page
            do { decoded = try JSONDecoder().decode(Page.self, from: data) }
            catch { throw DeckError.message("OpenAI Costs API returned unrecognized reporting data.") }
            for bucket in decoded.data {
                let date = Date(timeIntervalSince1970: Double(bucket.startTime))
                let end = Date(timeIntervalSince1970: Double(bucket.endTime))
                guard date >= start, date <= now, end > date, calendar.startOfDay(for: date) == date,
                      calendar.date(byAdding: .day, value: 1, to: date).map({ end <= $0 }) == true, daily[date] == nil else {
                    throw DeckError.message("OpenAI Costs API returned overlapping or unexpected daily buckets.")
                }
                var subtotal = 0.0
                for result in bucket.results {
                    guard result.amount.currency.lowercased() == "usd", result.amount.value.isFinite else {
                        throw DeckError.message("OpenAI Costs API returned an invalid USD amount.")
                    }
                    subtotal += result.amount.value
                }
                guard subtotal.isFinite else { throw DeckError.message("OpenAI Costs API returned an invalid USD total.") }
                daily[date] = subtotal
                through = max(through ?? start, min(end, now))
            }
            if !decoded.hasMore {
                let sum = daily.values.reduce(0, +)
                guard sum.isFinite else { throw DeckError.message("OpenAI Costs API returned an invalid monthly total.") }
                return APISpendSnapshot(sourceID: Self.sourceID(profileID: profileID), sourceName: sourceName,
                    todayUSD: daily[today], monthUSD: daily.isEmpty ? nil : sum,
                    fetchedAt: now, costsThrough: through, currentDayAvailable: daily[today] != nil,
                    warning: daily[today] == nil ? "Today's UTC spending is awaiting a provider report." : nil,
                    dashboardBilling: observations.read(profileID: profileID, sourceName: sourceName, now: now),
                    budgetKind: "creditBalance", providerConnectionConfirmed: true, independentCostsSource: true)
            }
            guard let next = decoded.nextPage, !next.isEmpty, next.utf8.count <= 4096, cursors.insert(next).inserted else {
                throw DeckError.message("OpenAI Costs API returned invalid pagination.")
            }
            page = next
        }
        throw DeckError.message("OpenAI Costs API reporting exceeded the permitted page count.")
    }

    private struct Page: Decodable {
        let data: [Bucket]
        let hasMore: Bool
        let nextPage: String?
        enum CodingKeys: String, CodingKey { case data, hasMore = "has_more", nextPage = "next_page" }
    }
    private struct Bucket: Decodable {
        let startTime: Int64
        let endTime: Int64
        let results: [Cost]
        enum CodingKeys: String, CodingKey { case startTime = "start_time", endTime = "end_time", results }
    }
    private struct Cost: Decodable { let amount: Amount }
    private struct Amount: Decodable {
        let value: Double
        let currency: String
    }

    private nonisolated static func keychainQuery(profileID: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: profileID.uuidString.lowercased(),
         kSecAttrSynchronizable as String: false]
    }

    private nonisolated static func credential(profileID: UUID) throws -> String {
        var query = keychainQuery(profileID: profileID)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            throw DeckError.message(status == errSecItemNotFound ? "Connect this profile to OpenAI organization costs using an Admin API key." : "The profile's billing credential is unavailable in Keychain.")
        }
        return key
    }

    private nonisolated static func storeCredential(profileID: UUID, key: String) throws {
        let query = keychainQuery(profileID: profileID)
        let data = Data(key.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrLabel as String] = "Profile Deck OpenAI organization costs"
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw DeckError.message("The verified billing key could not be saved to Keychain.")
            }
            return
        }
        throw DeckError.message("The verified billing key could not be updated in Keychain.")
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private nonisolated static func request(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do { return try await session.data(for: request) }
        catch { throw DeckError.message("OpenAI Costs API could not be reached. Check the connection and retry.") }
    }
}
