import XCTest
@testable import ProfileDeck

final class OpenAIOrganizationBillingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_783_080_000) // July 3, 2026, 12:00 UTC
    private let profileID = UUID()

    func testDocumentedOrganizationCostsAndReportedZeroToday() async throws {
        let today = Int64(now.timeIntervalSince1970) / 86_400 * 86_400
        let month = today - 2 * 86_400
        let end = Int64(now.timeIntervalSince1970)
        let billing = OpenAIOrganizationBilling { request in
            XCTAssertEqual(request.url?.host, "api.openai.com")
            XCTAssertEqual(request.url?.path, "/v1/organization/costs")
            let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            XCTAssertEqual(items.first(where: { $0.name == "start_time" })?.value, String(month))
            XCTAssertEqual(items.first(where: { $0.name == "end_time" })?.value, String(end))
            XCTAssertEqual(items.first(where: { $0.name == "bucket_width" })?.value, "1d")
            let body = """
                {"data":[{"start_time":\(month),"end_time":\(month+86400),"results":[{"amount":{"currency":"usd","value":12.25}}]},
                {"start_time":\(today),"end_time":\(today+86400),"results":[]}],"has_more":false,"next_page":null}
                """
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let reading = try await billing.read(profileID: profileID, sourceName: "Fixture", key: "synthetic-admin-key", now: now)
        XCTAssertEqual(reading.sourceID, OpenAIOrganizationBilling.sourceID(profileID: profileID))
        XCTAssertEqual(reading.currentToday(at: now), 0)
        XCTAssertEqual(reading.currentMonth(at: now), 12.25)
        XCTAssertTrue(reading.currentDayAvailable)
        XCTAssertNil(reading.currentCredit(at: now))
        XCTAssertNil(reading.currentToday(at: now.addingTimeInterval(901)))
        XCTAssertNil(reading.currentMonth(at: now.addingTimeInterval(901)))
    }

    func testMissingTodayAndEmptyDataAreNotRelabeledAsZero() async throws {
        let today = Int64(now.timeIntervalSince1970) / 86_400 * 86_400
        let billing = OpenAIOrganizationBilling { request in
            let body = "{\"data\":[{\"start_time\":\(today-86400),\"end_time\":\(today),\"results\":[{\"amount\":{\"currency\":\"usd\",\"value\":-3.5}}]}],\"has_more\":false}"
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let reading = try await billing.read(profileID: profileID, sourceName: "Fixture", key: "synthetic", now: now)
        XCTAssertNil(reading.currentToday(at: now))
        XCTAssertEqual(reading.currentMonth(at: now), -3.5)
        XCTAssertFalse(reading.currentDayAvailable)
        let empty = OpenAIOrganizationBilling { request in
            (Data(#"{"data":[],"has_more":false}"#.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let missing = try await empty.read(profileID: profileID, sourceName: "Fixture", key: "synthetic", now: now)
        XCTAssertNil(missing.currentToday(at: now))
        XCTAssertNil(missing.currentMonth(at: now))
    }

    func testAuthorizationAndMalformedPageDoNotExposeResponseBody() async throws {
        for (code, body) in [(403, "sensitive provider response"), (200, #"{"data":[],"has_more":true,"next_page":null}"#)] {
            let billing = OpenAIOrganizationBilling { request in
                (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!)
            }
            do {
                _ = try await billing.read(profileID: profileID, sourceName: "Fixture", key: "synthetic", now: now)
                XCTFail("The provider failure must be surfaced")
            } catch { XCTAssertFalse(error.localizedDescription.contains(body)) }
        }
    }

    func testDashboardOnlyReadingIsProfileScopedAndExpires() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let observations = OpenAIBillingObservationStore(directory: directory)
        let observed = now.addingTimeInterval(-60)
        try observations.record(profileID: profileID, sourceName: "Fixture API", organization: "Fixture",
            observedAt: observed, creditUSD: 20.25, monthSpendUSD: 14.75, now: now)
        XCTAssertNil(observations.read(profileID: UUID(), sourceName: "Fixture API", now: now))
        XCTAssertNil(observations.read(profileID: profileID, sourceName: "Other API", now: now))
        XCTAssertNil(observations.read(profileID: profileID, sourceName: "Fixture API", now: now.addingTimeInterval(901)))
        let billing = OpenAIOrganizationBilling(transport: { _ in
            XCTFail("Dashboard-only reading must not contact the Costs API without a key.")
            throw DeckError.message("Unexpected request")
        }, observations: observations, credentialLoader: { _ in throw DeckError.message("Connect a credential") })
        let reading = try await billing.read(profileID: profileID, sourceName: "Fixture API", now: now)
        XCTAssertEqual(reading.providerConnectionConfirmed, false)
        XCTAssertNil(reading.currentToday(at: now))
        XCTAssertEqual(reading.currentMonth(at: now), 14.75)
        XCTAssertEqual(reading.currentCredit(at: now), 20.25)
        XCTAssertEqual(reading.currentMonthObservation(at: now), observed)
        XCTAssertEqual(reading.currentCreditObservation(at: now), observed)
        XCTAssertNil(reading.currentMonth(at: now.addingTimeInterval(901)))
        XCTAssertNil(reading.currentCredit(at: now.addingTimeInterval(901)))
        do {
            _ = try await billing.read(profileID: profileID, sourceName: "Fixture API", now: now.addingTimeInterval(901))
            XCTFail("An expired dashboard reading cannot compensate for a disconnected Costs API.")
        } catch { XCTAssertEqual(error.localizedDescription, "Connect a credential") }
    }

    func testLegacySnapshotNeverAppearsAsIndependentCurrentData() {
        let legacy = APISpendSnapshot(sourceID: "old", sourceName: "Legacy", todayUSD: 12, monthUSD: 45,
            fetchedAt: now, costsThrough: now, currentDayAvailable: true, warning: nil,
            providerConnectionConfirmed: true)
        XCTAssertNil(legacy.currentToday(at: now))
        XCTAssertNil(legacy.currentMonth(at: now))
        XCTAssertNil(legacy.currentCredit(at: now))
    }
}
