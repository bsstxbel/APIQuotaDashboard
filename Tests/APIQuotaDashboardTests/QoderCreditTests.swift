import XCTest
@testable import APIQuotaDashboard

final class QoderCreditTests: XCTestCase {
    /// 取自本机真实客户端响应的结构（`GET https://openapi.qoder.com.cn/sash/api/v2/me/usage`）。
    /// 账号标识已替换为占位值，字段名与层级保持与线上一致。
    private let liveResponse = """
    {"displayMode":"qoder","qoderUsage":{
      "userId":"00000000-0000-0000-0000-000000000000",
      "userType":"personal_professional_trial",
      "usageType":"credits",
      "expiresAt":1791381302245,
      "isQuotaExceeded":0,
      "isPlanQuotaProrated":0,
      "totalUsagePercentage":0,
      "upgradeUrl":"https://qoder.com/pricing?client=qoder",
      "userQuota":{"total":300,"used":12.5,"remaining":287.5,"percentage":4,"unit":"credits"},
      "addOnQuota":{"total":200,"used":0,"remaining":200,"percentage":0,"unit":"credits",
                    "detailUrl":"https://qoder.com/account/usage"}
    }}
    """

    private func parseLive() throws -> QoderCreditSummary {
        try QoderCreditReader.parse(data: Data(liveResponse.utf8), statusCode: 200)
    }

    // MARK: - 响应解析

    func testParseSummarizesBucketsAndRemainingCredits() throws {
        let summary = try parseLive()
        XCTAssertEqual(summary.buckets.count, 2)
        XCTAssertEqual(summary.buckets.map(\.label), ["订阅额度", "加量包"])
        XCTAssertEqual(summary.totalCredits, 500, accuracy: 0.001)
        XCTAssertEqual(summary.remainingCredits, 487.5, accuracy: 0.001)
        XCTAssertEqual(summary.usedCredits, 12.5, accuracy: 0.001)
        XCTAssertEqual(summary.unit, "credits")
        XCTAssertFalse(summary.isEnterprise)
        XCTAssertFalse(summary.isQuotaExceeded)
    }

    func testPrimaryBucketIsSubscriptionQuota() throws {
        let summary = try parseLive()
        let primary = try XCTUnwrap(summary.primaryBucket)
        XCTAssertEqual(primary.label, QoderCreditSummary.subscriptionLabel)
        XCTAssertEqual(primary.remaining, 287.5, accuracy: 0.001)
    }

    func testFractionRemainingUsesAllBuckets() throws {
        let summary = try parseLive()
        let fraction = try XCTUnwrap(summary.fractionRemaining)
        XCTAssertEqual(fraction, 487.5 / 500, accuracy: 0.000001)
        XCTAssertTrue((0...1).contains(fraction))
    }

    func testMenuBarTitleUsesTotalRemainingCredits() throws {
        let summary = try parseLive()
        XCTAssertEqual(summary.menuBarTitle, "487.5")
    }

    func testRenewalDateComesFromMillisecondsEpoch() throws {
        let summary = try parseLive()
        let date = try XCTUnwrap(summary.renewsAt)
        XCTAssertEqual(QoderCreditSummary.dateFormatter.string(from: date), "2026-10-07")
    }

    func testRowsListBucketsPlanAndRenewal() throws {
        let summary = try parseLive()
        let rows = summary.rows
        XCTAssertEqual(rows.first?.0, "剩余积分")
        XCTAssertEqual(rows.first?.1, "487.50 / 500 credits")
        XCTAssertTrue(rows.contains { $0.0 == "订阅额度" && $0.1 == "287.50 / 300 credits" })
        XCTAssertTrue(rows.contains { $0.0 == "加量包" && $0.1 == "200 / 200 credits" })
        XCTAssertTrue(rows.contains { $0.0 == "本期已用" && $0.1 == "12.50 credits" })
        XCTAssertTrue(rows.contains { $0.0 == "续期日期" && $0.1 == "2026-10-07" })
        XCTAssertTrue(rows.contains { $0.0 == "套餐类型" && $0.1 == "专业版试用" })
    }

    func testSnakeCaseFieldNamesAreAccepted() throws {
        let payload = """
        {"display_mode":"qoder","qoder_usage":{
          "user_type":"personal_professional",
          "user_quota":{"total":100,"used":40,"remaining":60,"unit":"credits"}
        }}
        """
        let summary = try QoderCreditReader.parse(data: Data(payload.utf8))
        XCTAssertEqual(summary.buckets.count, 1)
        XCTAssertEqual(summary.remainingCredits, 60, accuracy: 0.001)
        XCTAssertEqual(QoderCreditReader.planLabel(for: summary.userType), "专业版")
    }

    func testRemainingIsDerivedWhenServerOmitsIt() throws {
        let payload = """
        {"displayMode":"qoder","qoderUsage":{
          "userQuota":{"total":1000,"used":250,"unit":"credits"}
        }}
        """
        let summary = try QoderCreditReader.parse(data: Data(payload.utf8))
        XCTAssertEqual(summary.remainingCredits, 750, accuracy: 0.001)
        XCTAssertEqual(summary.menuBarTitle, "750")
    }

    func testExceededQuotaIsReported() throws {
        let payload = """
        {"displayMode":"qoder","qoderUsage":{
          "isQuotaExceeded":true,
          "userQuota":{"total":300,"used":300,"remaining":0,"unit":"credits"}
        }}
        """
        let summary = try QoderCreditReader.parse(data: Data(payload.utf8))
        XCTAssertTrue(summary.isQuotaExceeded)
        XCTAssertEqual(summary.menuBarTitle, "0")
        XCTAssertTrue(summary.rows.contains { $0.0 == "额度状态" && $0.1 == "本期额度已用尽" })
    }

    func testEmptyBucketsFallBackToPlaceholderTitle() throws {
        let payload = #"{"displayMode":"qoder","qoderUsage":{"userType":"free"}}"#
        let summary = try QoderCreditReader.parse(data: Data(payload.utf8))
        XCTAssertTrue(summary.buckets.isEmpty)
        XCTAssertEqual(summary.menuBarTitle, "—")
        XCTAssertNil(summary.fractionRemaining)
    }

    func testEnterpriseModeHasNoNumbersButKeepsDetailLink() throws {
        let payload = """
        {"displayMode":"enterprise","enterpriseUsage":{
          "openMode":"seat","detailUrl":"https://qoder.com/account/teams/usage"
        }}
        """
        let summary = try QoderCreditReader.parse(data: Data(payload.utf8))
        XCTAssertTrue(summary.isEnterprise)
        XCTAssertEqual(summary.menuBarTitle, "企业版")
        XCTAssertTrue(summary.buckets.isEmpty)
        XCTAssertEqual(summary.rows.first?.0, "账户类型")
        XCTAssertEqual(summary.detailURL?.absoluteString, "https://qoder.com/account/teams/usage")
    }

    func testNonZeroCodeThrowsAPIError() {
        let payload = #"{"code":40301,"message":"forbidden"}"#
        XCTAssertThrowsError(try QoderCreditReader.parse(data: Data(payload.utf8), statusCode: 403)) { error in
            guard case QoderCreditError.apiError(let code, let message) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(code, 40301)
            XCTAssertEqual(message, "forbidden")
        }
    }

    func testUnauthorizedCodeMapsToSessionExpired() {
        let payload = #"{"code":401,"message":"token expired"}"#
        XCTAssertThrowsError(try QoderCreditReader.parse(data: Data(payload.utf8), statusCode: 200)) { error in
            guard case QoderCreditError.sessionExpired = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testServerErrorStatusMapsToRequestFailed() {
        let payload = #"{"message":"upstream error"}"#
        XCTAssertThrowsError(try QoderCreditReader.parse(data: Data(payload.utf8), statusCode: 502)) { error in
            guard case QoderCreditError.requestFailed(let status, let detail) = error else {
                return XCTFail("unexpected error: \(error)")
            }
            XCTAssertEqual(status, 502)
            XCTAssertEqual(detail, "upstream error")
        }
    }

    func testNonJSONBodyThrowsRequestFailed() {
        XCTAssertThrowsError(try QoderCreditReader.parse(data: Data("<html>401</html>".utf8), statusCode: 401))
    }

    // MARK: - 数值与时间格式

    func testCompactNumberBoundaries() {
        XCTAssertEqual(QoderCreditSummary.compactNumber(0), "0")
        XCTAssertEqual(QoderCreditSummary.compactNumber(950), "950")
        XCTAssertEqual(QoderCreditSummary.compactNumber(2_400), "2400")
        XCTAssertEqual(QoderCreditSummary.compactNumber(12_500), "1.2万")
        XCTAssertEqual(QoderCreditSummary.compactNumber(238_000_000), "2.4亿")
    }

    func testPreciseNumberKeepsTwoDecimals() {
        XCTAssertEqual(QoderCreditSummary.preciseNumber(300), "300")
        XCTAssertEqual(QoderCreditSummary.preciseNumber(12.5), "12.50")
        XCTAssertEqual(QoderCreditSummary.preciseNumber(2389.17), "2389.17")
    }

    func testDateValueAcceptsISOStringSecondsAndMilliseconds() throws {
        let iso = try XCTUnwrap(QoderCreditReader.dateValue("2026-10-23T13:59:37Z"))
        XCTAssertEqual(QoderCreditSummary.dateFormatter.string(from: iso), "2026-10-23")
        let seconds = try XCTUnwrap(QoderCreditReader.dateValue(1_791_381_302))
        let millis = try XCTUnwrap(QoderCreditReader.dateValue(1_791_381_302_245))
        XCTAssertEqual(QoderCreditSummary.dateFormatter.string(from: seconds), "2026-10-07")
        XCTAssertEqual(QoderCreditSummary.dateFormatter.string(from: millis), "2026-10-07")
        XCTAssertNil(QoderCreditReader.dateValue(""))
        XCTAssertNil(QoderCreditReader.dateValue(nil))
    }

    func testPlanLabelsCoverKnownUserTypes() {
        XCTAssertEqual(QoderCreditReader.planLabel(for: "free"), "免费版")
        XCTAssertEqual(QoderCreditReader.planLabel(for: "personal_professional_trial"), "专业版试用")
        XCTAssertEqual(QoderCreditReader.planLabel(for: "personal_professional"), "专业版")
        XCTAssertEqual(QoderCreditReader.planLabel(for: "team"), "企业/团队版")
        // 新版本引入未知标识时原样展示，避免显示为空。
        XCTAssertEqual(QoderCreditReader.planLabel(for: "personal_ultra_v2"), "personal_ultra_v2")
        XCTAssertNil(QoderCreditReader.planLabel(for: "  "))
    }

    // MARK: - 端点与请求头

    func testUsageURLUsesOfficialHost() throws {
        let url = try QoderCreditReader.usageURL()
        XCTAssertEqual(url.absoluteString, "https://openapi.qoder.com.cn/sash/api/v2/me/usage")
    }

    func testEndpointAcceptsSchemeAndTrailingSlash() throws {
        let url = try QoderCreditReader.usageURL(host: "https://openapi.qoder.com.cn/")
        XCTAssertEqual(url.host, "openapi.qoder.com.cn")
    }

    func testUntrustedEndpointIsRejected() {
        XCTAssertThrowsError(try QoderCreditReader.usageURL(host: "evil.example.com")) { error in
            guard case QoderCreditError.unsupportedEndpoint = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
        // 后缀混淆必须失败：qoder.com.cn.evil.com 不属于官方域。
        XCTAssertThrowsError(try QoderCreditReader.usageURL(host: "qoder.com.cn.evil.com"))
        XCTAssertFalse(QoderCreditReader.isTrustedHost("notqoder.com"))
    }

    func testRequestCarriesClientHeaders() throws {
        let session = QoderCreditReader.Session(
            accessToken: "dt-example",
            expiresAt: nil
        )
        let request = QoderCreditReader.request(for: session, url: try QoderCreditReader.usageURL())
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer dt-example")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cosy-ClientType"), "10")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Qoder")
    }

    // MARK: - 会话解密（Chromium macOS safeStorage 布局）

    func testDerivedKeyMatchesKnownVector() {
        let key = QoderCreditReader.derivedKey(fromPassphrase: Data("qoder-test-passphrase".utf8))
        XCTAssertEqual(key.count, 16)
        XCTAssertEqual(key.map { String(format: "%02x", $0) }.joined(), "ca014833f0b4d3fd461a69e2d4c4db92")
    }

    func testSessionDecryptsV10Layout() throws {
        let ciphertext = try makeV10Ciphertext(
            #"{"schemaVersion":1,"token":"dt-abc","expiresAt":"2999-01-01T00:00:00Z","user":{"id":"u1"}}"#
        )
        let session = try QoderCreditReader.session(
            fromCiphertext: ciphertext,
            passphrase: Data(passphrase.utf8)
        )
        XCTAssertEqual(session.accessToken, "dt-abc")
        let expiresAt = try XCTUnwrap(session.expiresAt)
        XCTAssertGreaterThan(expiresAt.timeIntervalSinceNow, 0)
    }

    /// 解密层只负责还原令牌；过期判定发生在 `fetch`，避免两种职责混在一起。
    func testExpiredSessionStillDecryptsButExposesPastExpiry() throws {
        let ciphertext = try makeV10Ciphertext(
            #"{"schemaVersion":1,"token":"dt-abc","expiresAt":"2020-01-01T00:00:00Z"}"#
        )
        let session = try QoderCreditReader.session(
            fromCiphertext: ciphertext,
            passphrase: Data(passphrase.utf8)
        )
        XCTAssertEqual(session.accessToken, "dt-abc")
        XCTAssertLessThan(try XCTUnwrap(session.expiresAt).timeIntervalSinceNow, 0)
    }

    func testSessionWithoutTokenThrowsNotLoggedIn() throws {
        let ciphertext = try makeV10Ciphertext(#"{"schemaVersion":1,"user":{"id":"u1"}}"#)
        XCTAssertThrowsError(
            try QoderCreditReader.session(fromCiphertext: ciphertext, passphrase: Data(passphrase.utf8))
        ) { error in
            guard case QoderCreditError.notLoggedIn = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testGarbageCiphertextThrowsDecryptFailed() {
        XCTAssertThrowsError(
            try QoderCreditReader.session(
                fromCiphertext: Data("not-a-session".utf8),
                passphrase: Data(passphrase.utf8)
            )
        ) { error in
            guard case QoderCreditError.decryptFailed = error else {
                return XCTFail("unexpected error: \(error)")
            }
        }
    }

    func testRawLooksLikeSessionChecksV10Prefix() {
        XCTAssertTrue(QoderCreditReader.rawLooksLikeSession(Data(("v10" + String(repeating: "x", count: 40)).utf8)))
        XCTAssertFalse(QoderCreditReader.rawLooksLikeSession(Data("v20tiny".utf8)))
    }

    private let passphrase = "qoder-test-passphrase"

    /// 按实测布局构造密文：`"v10" + AES-128-CBC(PBKDF2 派生密钥, 16 个空格 IV, 明文)`。
    private func makeV10Ciphertext(_ json: String) throws -> Data {
        let key = QoderCreditReader.derivedKey(fromPassphrase: Data(passphrase.utf8))
        let cipher = try XCTUnwrap(
            AESCCBCryptor.encrypt(key: key, iv: QoderCreditReader.legacyIV, plain: Data(json.utf8))
        )
        return Data("v10".utf8) + cipher
    }
}
