import XCTest
@testable import APIQuotaDashboard

final class WorkBuddyCreditTests: XCTestCase {
    /// 取自官方计费接口的真实响应结构（`POST /billing/meter/get-user-resource-summary`）。
    private let liveResponse = """
    {"code":0,"msg":"OK","requestId":"a4555de99636435d83ec363afe16ff32","data":{"Packages":[
      {"PackageCode":"TCACA_code_007_nzdH5h4Nl0","CycleTotalCapacity":"1900","CycleRemainCapacity":"1900","CycleUsedCapacity":"0","CycleFrozenCapacity":"0","CapacityUnit":"credits"},
      {"PackageCode":"TCACA_code_008_cfWoLwvjU4","CycleTotalCapacity":"500","CycleRemainCapacity":"489.17","CycleUsedCapacity":"10.83","CycleFrozenCapacity":"0","CapacityUnit":"credits"}
    ],"SubscriptionPackageCode":"","IsPaidUser":false,"IsProtectedPriceUser":false}}
    """

    private func parseLive() throws -> WorkBuddyCreditSummary {
        try WorkBuddyCreditReader.parse(data: Data(liveResponse.utf8), statusCode: 200)
    }

    func testParseSummarizesRemainingAndTotalCredits() throws {
        let summary = try parseLive()
        XCTAssertEqual(summary.packages.count, 2)
        XCTAssertEqual(summary.totalCredits, 2400, accuracy: 0.001)
        XCTAssertEqual(summary.remainingCredits, 2389.17, accuracy: 0.001)
        XCTAssertEqual(summary.usedCredits, 10.83, accuracy: 0.001)
        XCTAssertEqual(summary.unit, "credits")
        XCTAssertFalse(summary.isPaidUser)
    }

    func testFractionRemainingIsNormalized() throws {
        let summary = try parseLive()
        let fraction = try XCTUnwrap(summary.fractionRemaining)
        XCTAssertEqual(fraction, 2389.17 / 2400, accuracy: 0.000001)
        XCTAssertTrue((0...1).contains(fraction))
    }

    func testPackageUsedFraction() throws {
        let summary = try parseLive()
        XCTAssertEqual(try XCTUnwrap(summary.packages[1].usedFraction), 10.83 / 500, accuracy: 0.000001)
        XCTAssertEqual(summary.packages[0].usedFraction, 0)
    }

    func testPackageWithoutCapacityIsDropped() throws {
        let payload = """
        {"code":0,"data":{"Packages":[
          {"PackageCode":"empty","CycleTotalCapacity":"0","CycleRemainCapacity":"0","CycleUsedCapacity":"0"}
        ],"IsPaidUser":true}}
        """
        let summary = try WorkBuddyCreditReader.parse(data: Data(payload.utf8))
        XCTAssertTrue(summary.packages.isEmpty)
        XCTAssertEqual(summary.totalCredits, 0)
        XCTAssertNil(summary.fractionRemaining)
        XCTAssertTrue(summary.isPaidUser)
    }

    func testMenuBarTitleUsesRemainingCredits() throws {
        let summary = try parseLive()
        XCTAssertEqual(summary.menuBarTitle, "2389.2")
    }

    func testCompactNumberBoundaries() {
        XCTAssertEqual(WorkBuddyCreditSummary.compactNumber(0), "0")
        XCTAssertEqual(WorkBuddyCreditSummary.compactNumber(950), "950")
        XCTAssertEqual(WorkBuddyCreditSummary.compactNumber(2_400), "2400")
        XCTAssertEqual(WorkBuddyCreditSummary.compactNumber(12_500), "1.2万")
        XCTAssertEqual(WorkBuddyCreditSummary.compactNumber(238_000_000), "2.4亿")
    }

    func testPreciseNumberKeepsTwoDecimals() {
        XCTAssertEqual(WorkBuddyCreditSummary.preciseNumber(1900), "1900")
        XCTAssertEqual(WorkBuddyCreditSummary.preciseNumber(10.83), "10.83")
        XCTAssertEqual(WorkBuddyCreditSummary.preciseNumber(2389.17), "2389.17")
    }

    func testRowsStartWithRemainingOverTotal() throws {
        let summary = try parseLive()
        let rows = summary.rows
        XCTAssertEqual(rows.first?.0, "剩余积分")
        XCTAssertEqual(rows.first?.1, "2389.17 / 2400 credits")
        XCTAssertTrue(rows.contains { $0.0 == "账户类型" && $0.1 == "免费用户" })
        XCTAssertTrue(rows.contains { $0.0 == "本期已用" })
    }

    func testNonZeroCodeThrowsAPIError() {
        let payload = """
        {"code":10085,"msg":"请求不合法，如有疑问请联系客服","requestId":"x"}
        """
        XCTAssertThrowsError(try WorkBuddyCreditReader.parse(data: Data(payload.utf8), statusCode: 403)) { error in
            guard case WorkBuddyCreditError.apiError(let code, _) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(code, 10085)
        }
    }

    func testUnauthorizedCodeMapsToSessionExpired() {
        let payload = #"{"code":401,"msg":"unauthorized"}"#
        XCTAssertThrowsError(try WorkBuddyCreditReader.parse(data: Data(payload.utf8), statusCode: 200)) { error in
            guard case WorkBuddyCreditError.sessionExpired = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testMissingDataThrows() {
        let payload = #"{"code":0,"msg":"OK"}"#
        XCTAssertThrowsError(try WorkBuddyCreditReader.parse(data: Data(payload.utf8), statusCode: 200))
    }

    func testNonJSONBodyThrowsRequestFailed() {
        XCTAssertThrowsError(try WorkBuddyCreditReader.parse(data: Data("<html>401</html>".utf8), statusCode: 401))
    }

    func testTrustedEndpointBuildsSummaryURL() throws {
        let url = try WorkBuddyCreditReader.summaryURL(for: "copilot.tencent.com")
        XCTAssertEqual(url.absoluteString, "https://copilot.tencent.com/billing/meter/get-user-resource-summary")
    }

    func testEndpointAcceptsSchemeAndTrailingSlash() throws {
        let url = try WorkBuddyCreditReader.summaryURL(for: "https://copilot.tencent.com/")
        XCTAssertEqual(url.host, "copilot.tencent.com")
    }

    func testUntrustedEndpointIsRejected() {
        XCTAssertThrowsError(try WorkBuddyCreditReader.summaryURL(for: "evil.example.com")) { error in
            guard case WorkBuddyCreditError.unsupportedEndpoint = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        XCTAssertThrowsError(try WorkBuddyCreditReader.summaryURL(for: "copilot.tencent.com.evil.com"))
    }

    func testRequestCarriesRequiredHeaders() throws {
        let session = WorkBuddyCreditReader.Session(
            accessToken: "token-value",
            userId: "user-1",
            domain: "copilot.tencent.com",
            expiresAt: nil
        )
        let request = WorkBuddyCreditReader.request(
            for: session,
            url: try WorkBuddyCreditReader.summaryURL(for: session.domain)
        )
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer token-value")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-User-Id"), "user-1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Domain"), "copilot.tencent.com")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Product"), "WorkBuddy")
        // 后端前置校验要求携带非脚本类 User-Agent（缺失或 Python-urllib 会返回 10085）。
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), WorkBuddyCreditReader.userAgent)
        XCTAssertNotNil(request.value(forHTTPHeaderField: "X-Request-ID"))
    }

    func testLoadSessionReadsTokenAndUserId() throws {
        let url = try makeSessionFile(
            account: #""account":{"uid":"uid-123"}"#,
            auth: #""accessToken":"abc","domain":"copilot.tencent.com","expiresAt":4102444800000"#
        )
        let session = try WorkBuddyCreditReader.loadSession(from: url)
        XCTAssertEqual(session.accessToken, "abc")
        XCTAssertEqual(session.userId, "uid-123")
        XCTAssertEqual(session.domain, "copilot.tencent.com")
        XCTAssertNotNil(session.expiresAt)
    }

    func testLoadSessionWithoutTokenThrowsNotLoggedIn() throws {
        let url = try makeSessionFile(account: #""account":{"uid":"uid-123"}"#, auth: #""accessToken":"""#)
        XCTAssertThrowsError(try WorkBuddyCreditReader.loadSession(from: url)) { error in
            guard case WorkBuddyCreditError.notLoggedIn = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testExpiredSessionIsRejected() throws {
        let url = try makeSessionFile(
            account: #""account":{"uid":"uid-123"}"#,
            auth: #""accessToken":"abc","domain":"copilot.tencent.com","expiresAt":1000000000"#
        )
        XCTAssertThrowsError(try WorkBuddyCreditReader.loadSession(from: url)) { error in
            guard case WorkBuddyCreditError.sessionExpired = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    private func makeSessionFile(account: String, auth: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("workbuddy-session-\(UUID().uuidString).info")
        let json = "{\(account),\"auth\":{\(auth)}}"
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}
