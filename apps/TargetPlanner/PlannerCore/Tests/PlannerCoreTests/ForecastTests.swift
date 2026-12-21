import Foundation
import Testing
@testable import PlannerCore

private let start = ISO8601DateFormatter().date(from: "2026-12-21T18:00:00Z")!

@Suite struct ForecastDecoderTests {
    @Test func documentedPerVariableArrays() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-arrays.json"))
        #expect(f.utcStart == start)
        #expect(f.modelTime == "2026122112")
        #expect(f.creditCost == 130)
        #expect(f.creditsRemaining == 99870)
        #expect(f.series[ForecastField.cloudCover.rawValue] == [80, 40, 5])   // ordered by HourOffset
        #expect(f.color(.cloudCover, hour: 2) == "#0b3d91")
        #expect(f.value(.seeing, hour: 1) == 4.0)
        #expect(f.value(.temperature, hour: 0) == 271.15)
        #expect(f.value(.temperature, hour: 1) == nil)                       // gap
        #expect(f.value(.temperature, hour: 2) == 270.5)
        #expect(f.series[ForecastField.transparency.rawValue] == nil)        // null = not requested
        #expect(f.value(.windSpeed, hour: 0) == 6.7)                         // bare number
        #expect(f.hourCount == 3)
    }

    @Test func hourlyForecastLayoutKeepsContiguousHours() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-hourly.json"))
        #expect(f.utcStart == start)
        #expect(f.creditCost == 15)
        #expect(f.creditsRemaining == 99740)
        #expect(f.series[ForecastField.cloudCover.rawValue] == [10, 20, 30]) // stops at the 3-hour step
        #expect(f.value(.seeing, hour: 1) == 2.5)
        #expect(f.value(.windDirection, hour: 2) == 280)
        #expect(f.hourCount == 3)
    }

    /// Jake's first real v2 response (build 42.1, 2026-12-13): HourlyForecast layout, 82 hourly steps.
    @Test func realResponseFromDevice() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-real-2026-12-13.json"))
        #expect(f.utcStart == ISO8601DateFormatter().date(from: "2026-12-13T15:00:00Z")!)
        #expect(f.modelTime == "2026121312")
        #expect(f.creditCost == 130)
        #expect(f.creditsRemaining == 99870)
        #expect(f.hourCount == 82)
        for field in ForecastField.allCases {
            #expect(f.series[field.rawValue]?.compactMap { $0 }.count == 82, "\(field)")
        }
        #expect(f.value(.seeing, hour: 0) == 3.0)
        #expect(f.color(.seeing, hour: 0) == "#62A2E2")
        #expect(f.value(.temperature, hour: 0) == 275.15)
        // Hour 23 (Mon 09:00 EST) is overcast with seeing 0: no seeing forecast.
        #expect(f.value(.seeing, hour: 23) == 0)
        #expect(f.seeing(hour: 23) == nil)
        #expect(f.seeing(hour: 10) == 3.0)                   // 8 PM EST, blue; better than 9 PM's 2
        #expect(f.seeing(hour: 11) == 2.0)
    }

    @Test func hourLookupByDate() throws {
        let f = try ForecastDecoder.decode(Fixture.data("forecast/v2-arrays.json"))
        #expect(f.value(.cloudCover, at: start.addingTimeInterval(90 * 60)) == 40)
        #expect(f.hourIndex(for: start.addingTimeInterval(-1)) == nil)
        #expect(f.hourIndex(for: start.addingTimeInterval(3 * 3600)) == nil)
    }

    @Test func errorsAndEmptyResponses() {
        #expect(throws: ForecastDecodingError.notJSONObject) { try ForecastDecoder.decode(Data("[1,2]".utf8)) }
        #expect(throws: ForecastDecodingError.apiError("No Data")) {
            try ForecastDecoder.decode(Data(#"{"ErrorInfo": "No Data"}"#.utf8))
        }
        #expect(throws: ForecastDecodingError.noHourlyForecast) { try ForecastDecoder.decode(Data("{}".utf8)) }
        #expect(throws: ForecastDecodingError.unreadableStartTime("soon")) {
            try ForecastDecoder.decode(Data(#"{"Cloud": [{"Value": {"ActualValue": 1}, "HourOffset": 0, "UTCForecastHour": "soon"}]}"#.utf8))
        }
        #expect(throws: ForecastDecodingError.missingStartTime) {
            try ForecastDecoder.decode(Data(#"{"Cloud": [{"Value": {"ActualValue": 1}, "HourOffset": 0}]}"#.utf8))
        }
    }

    @Test func errorInfoMessage() {
        #expect(ForecastDecoder.errorMessage(Data(#"{"ErrorInfo": "Latitude must be -90..90"}"#.utf8)) == "Latitude must be -90..90")
        #expect(ForecastDecoder.errorMessage(Data(#"{"ErrorInfo": {"ErrorMessage": "Invalid API key"}}"#.utf8)) == "Invalid API key")
        #expect(ForecastDecoder.errorMessage(Data("oops".utf8)) == nil)
    }
}

@Suite struct RefreshPolicyTests {
    let policy = RefreshPolicy()
    let now = ISO8601DateFormatter().date(from: "2026-12-21T20:00:00Z")!
    var today: String { CreditLedger.utcDay(of: now) }

    @Test func dailyCreditCeiling() {
        let full = CreditLedger(utcDay: today, creditsUsed: 1171)
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: nil, ledger: full) == .creditCeiling(used: 1171))
        let ok = CreditLedger(utcDay: today, creditsUsed: 1170)
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: nil, ledger: ok) == .allowed)
    }

    @Test func keepsAReserveOfReportedCredits() {
        let low = CreditLedger(utcDay: today, creditsRemaining: 649)
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: nil, ledger: low) == .creditReserve(remaining: 649))
        let ok = CreditLedger(utcDay: today, creditsRemaining: 650)
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: nil, ledger: ok) == .allowed)
    }

    @Test func newUTCDayResetsEverything() {
        let yesterday = CreditLedger(utcDay: "2026-12-20", creditsUsed: 1300, calls: [.foreground: 4], creditsRemaining: 10)
        #expect(policy.decide(.foreground, now: now, cacheFetchedAt: nil, ledger: yesterday) == .allowed)
    }

    @Test func callLimitsPerTrigger() {
        let ledger = CreditLedger(utcDay: today, creditsUsed: 30, calls: [.foreground: 4, .manual: 1])
        #expect(policy.decide(.foreground, now: now, cacheFetchedAt: nil, ledger: ledger) == .dailyCallLimit(.foreground, 4))
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: nil, ledger: ledger) == .allowed)
    }

    @Test func cacheAgeRules() {
        let ledger = CreditLedger(utcDay: today)
        let twoHours = now.addingTimeInterval(-7200)
        #expect(policy.decide(.foreground, now: now, cacheFetchedAt: twoHours, ledger: ledger) == .cacheFresh(age: 7200))
        #expect(policy.decide(.foreground, now: now, cacheFetchedAt: now.addingTimeInterval(-3 * 3600 - 1), ledger: ledger) == .allowed)
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: now.addingTimeInterval(-30 * 60), ledger: ledger) == .cacheFresh(age: 1800))
        #expect(policy.decide(.manual, now: now, cacheFetchedAt: twoHours, ledger: ledger) == .allowed)
    }

    @Test func worstCaseMonthStaysUnderAThirdOfTheAllowance() {
        let perDay = policy.maxCalls.values.reduce(0, +) * RefreshPolicy.estimatedCreditsPerCall
        #expect(perDay <= RefreshPolicy.dailyCreditCeiling)
        #expect(perDay * 31 < 100_000 / 3)
    }
}

final class FakeTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    var status = 200
    var body = Data()
    /// Thrown instead of answering (a failure below HTTP).
    var failure: Error?

    var requests: [URLRequest] { lock.withLock { _requests } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { _requests.append(request) }
        if let failure { throw failure }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }
}

@Suite struct ForecastServiceTests {
    let site = Sites.eastProvidence
    let now = ISO8601DateFormatter().date(from: "2026-12-21T20:00:00Z")!

    private func make(_ transport: FakeTransport, key: String? = "secret-key") -> (ForecastService, ForecastCache) {
        let cache = ForecastCache(directory: FileManager.default.temporaryDirectory
            .appending(path: "ForecastServiceTests-\(UUID().uuidString)"))
        let now = self.now
        let service = ForecastService(client: ForecastClient(transport: transport), cache: cache,
                                      keyProvider: { key }, clock: { now })
        return (service, cache)
    }

    @Test func successStoresAndTakesServerCreditNumbers() async throws {
        let t = FakeTransport()
        t.body = try Fixture.data("forecast/v2-arrays.json")
        let (service, cache) = make(t)
        let entry = try await service.refresh(.manual, site: site)
        #expect(entry.forecast.value(.cloudCover, hour: 2) == 5)
        #expect(cache.load()?.raw == t.body)
        #expect(await service.ledger().creditsUsed == 130)
        #expect(await service.ledger().creditsRemaining == 99870)
        #expect(await service.ledger().calls[.manual] == 1)
    }

    @Test func cachedRepeatCostReplacesTheEstimate() async throws {
        let t = FakeTransport()
        t.body = try Fixture.data("forecast/v2-hourly.json")
        let (service, _) = make(t)
        try await service.refresh(.manual, site: site)
        #expect(await service.ledger().creditsUsed == 15)
        #expect(await service.ledger().creditsRemaining == 99740)
    }

    @Test func refusedCallMakesNoRequest() async throws {
        let t = FakeTransport()
        let (service, cache) = make(t)
        try cache.saveLedger(CreditLedger(utcDay: CreditLedger.utcDay(of: now), creditsUsed: 1250))
        await #expect(throws: ForecastError.refused(.creditCeiling(used: 1250))) {
            try await service.refresh(.manual, site: site)
        }
        #expect(t.requests.isEmpty)
    }

    @Test func missingKeyMakesNoRequest() async {
        let t = FakeTransport()
        let (service, _) = make(t, key: nil)
        await #expect(throws: ForecastError.noAPIKey) { try await service.refresh(.foreground, site: site) }
        #expect(t.requests.isEmpty)
    }

    /// Code audit C1: a request that never left the phone costs no call and no credits, so opening the app offline
    /// any number of times leaves the day's refreshes intact. A timeout or a dropped connection still counts.
    @Test func aRequestThatWasNeverSentIsNotCounted() async throws {
        let t = FakeTransport()
        let (service, _) = make(t)
        for code in ForecastError.neverSentCodes {
            t.failure = URLError(code)
            for _ in 0..<6 {
                do {
                    try await service.refresh(.foreground, site: site)
                    Issue.record("refresh should fail")
                } catch {
                    guard case .notSent = error else {
                        Issue.record("\(code): \(error)")
                        continue
                    }
                }
            }
        }
        #expect(await service.ledger().calls[.foreground, default: 0] == 0)
        #expect(await service.ledger().creditsUsed == 0)
        #expect(await service.decision(for: .foreground, site: site) == .allowed)
        // Signal back: the next refresh goes through.
        t.failure = nil
        t.body = try Fixture.data("forecast/v2-arrays.json")
        try await service.refresh(.foreground, site: site)
        #expect(await service.ledger().calls[.foreground] == 1)
        #expect(await service.ledger().creditsUsed == 130)
    }

    @Test func aTimeoutOrDroppedConnectionStillCounts() async throws {
        for code in [URLError.Code.timedOut, .networkConnectionLost, .badServerResponse] {
            let t = FakeTransport()
            t.failure = URLError(code)
            let (service, _) = make(t)
            do {
                try await service.refresh(.foreground, site: site)
                Issue.record("refresh should fail")
            } catch {
                guard case .network = error else {
                    Issue.record("\(code): \(error)")
                    continue
                }
            }
            #expect(await service.ledger().calls[.foreground] == 1)
            #expect(await service.ledger().creditsUsed == RefreshPolicy.estimatedCreditsPerCall)
        }
    }

    @Test func failedCallKeepsTheGoodCache() async throws {
        let t = FakeTransport()
        t.body = try Fixture.data("forecast/v2-arrays.json")
        let (service, cache) = make(t)
        try await service.refresh(.manual, site: site)

        t.status = 403
        t.body = Data(#"{"ErrorInfo": "Invalid API key"}"#.utf8)
        // Second manual call is allowed by count but blocked by cache age, so use foreground with an old cache.
        _ = try cache.store(raw: try Fixture.data("forecast/v2-arrays.json"), fetchedAt: now.addingTimeInterval(-4 * 3600))
        await #expect(throws: ForecastError.unauthorized("Invalid API key")) {
            try await service.refresh(.foreground, site: site)
        }
        #expect(cache.load()?.forecast.value(.cloudCover, hour: 2) == 5)
    }

    @Test func refusedKeyDoesNotUseUpACall() async throws {
        let t = FakeTransport()
        t.status = 403
        let (service, cache) = make(t)
        for _ in 0..<3 {
            await #expect(throws: ForecastError.self) { try await service.refresh(.manual, site: site) }
        }
        #expect(t.requests.count == 3)                       // not blocked by the 2-call manual limit
        let ledger = cache.ledger(at: now)
        #expect(ledger.calls[.manual, default: 0] == 0)
        #expect(ledger.creditsUsed == 390)                   // credits stay booked

        t.status = 429                                       // rate limiting doesn't use a call either
        await #expect(throws: ForecastError.rateLimited) { try await service.refresh(.manual, site: site) }
        #expect(cache.ledger(at: now).calls[.manual, default: 0] == 0)

        t.status = 500                                       // other failures still count
        await #expect(throws: ForecastError.self) { try await service.refresh(.manual, site: site) }
        #expect(cache.ledger(at: now).calls[.manual, default: 0] == 1)
    }

    @Test func replacingTheKeyResetsCallsButNotCredits() async throws {
        let t = FakeTransport()
        t.status = 500
        let (service, cache) = make(t)
        for _ in 0..<2 {
            await #expect(throws: ForecastError.self) { try await service.refresh(.manual, site: site) }
        }
        await #expect(throws: ForecastError.self) { try await service.refresh(.manual, site: site) }
        #expect(t.requests.count == 2)                       // third was refused by the limit
        await service.keyReplaced()
        #expect(cache.ledger(at: now).calls.isEmpty)
        #expect(cache.ledger(at: now).creditsUsed == 260)
        t.body = try Fixture.data("forecast/v2-arrays.json")
        t.status = 200
        _ = try await service.refresh(.manual, site: site)
        #expect(t.requests.count == 3)
    }

    @Test func undecodableBodyKeepsTheGoodCache() async throws {
        let t = FakeTransport()
        let (service, cache) = make(t)
        _ = try cache.store(raw: try Fixture.data("forecast/v2-hourly.json"), fetchedAt: now.addingTimeInterval(-4 * 3600))
        t.body = Data("<html>maintenance</html>".utf8)
        await #expect(throws: ForecastError.self) { try await service.refresh(.foreground, site: site) }
        #expect(cache.load()?.forecast.creditsRemaining == 99740)
    }

    @Test func requestShape() throws {
        let request = try ForecastClient().request(observer: site, apiKey: "k")
        #expect(request.url?.absoluteString == "https://v2-api-public.astrospheric.com/api/GetForecastData")
        #expect(request.httpMethod == "POST")
        let body = try JSONSerialization.jsonObject(with: try #require(request.httpBody)) as? [String: Any]
        #expect(body?["APIKey"] as? String == "k")
        #expect(body?["Latitude"] as? Double == 41.81)
        #expect(body?["Longitude"] as? Double == -71.37)
        #expect(body?["Variables"] as? [String] == ["Cloud", "Transparency", "Seeing", "Temperature", "DewPoint", "Wind", "WindDirection"])
    }
}

@Suite struct APIKeyStoreTests {
    @Test func savesTrimmedAndRejectsBlank() throws {
        let store = APIKeyStore(backend: MemoryBackend())
        #expect(store.key() == nil)
        try store.save("  abc123 \n")
        #expect(store.key() == "abc123")
        #expect(throws: KeychainError.self) { try store.save("   ") }
        #expect(store.key() == "abc123")
    }

    @Test func normalizesPasteDebris() throws {
        #expect(APIKeyStore.normalize("\u{201C}ab cd\u{200B}ef\u{FEFF}\u{201D}\n") == "abcdef")
        #expect(APIKeyStore.normalize("'abc'") == "abc")
        #expect(APIKeyStore.normalize("a\tb\r\nc") == "abc")
        // A key stored by an older build with debris reads back clean.
        let backend = MemoryBackend()
        try backend.write(Data("abc\u{200B}def ".utf8), key: "astrospheric-api-key")
        #expect(APIKeyStore(backend: backend).key() == "abcdef")
    }

    @Test func fingerprintShowsLengthAndTail() {
        #expect(APIKeyStore.fingerprint("0123456789abcdef") == "16 characters, ends \u{2026}cdef")
        #expect(APIKeyStore.fingerprint("short") == "5 characters")
        #expect(APIKeyStore.fingerprint("0123456789abcdé") == "15 characters, ends \u{2026}bcdé, has non-ASCII characters")
    }
}

@Suite struct ErrorDetailTests {
    @Test func prefersErrorInfo() {
        let d = Data(#"{"ErrorInfo": {"ErrorMessage": "Bad key SECRETKEY"}}"#.utf8)
        #expect(ForecastDecoder.errorDetail(d, redacting: "SECRETKEY") == "Bad key [key]")
    }

    @Test func fallsBackToBodyTextAndRedacts() {
        let d = Data("<html>\n  Forbidden for SECRETKEY\n</html>".utf8)
        #expect(ForecastDecoder.errorDetail(d, redacting: "SECRETKEY") == "body: <html> Forbidden for [key] </html>")
        #expect(ForecastDecoder.errorDetail(Data(), redacting: "SECRETKEY") == "empty response body")
    }

    @Test func clipsLongBodies() {
        let d = Data(String(repeating: "x", count: 500).utf8)
        #expect(ForecastDecoder.errorDetail(d, redacting: "k").count == "body: ".count + 201)
    }
}
