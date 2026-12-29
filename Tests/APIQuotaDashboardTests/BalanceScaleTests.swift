import XCTest
@testable import APIQuotaDashboard

final class BalanceScaleTests: XCTestCase {
    func testCodexRetriesTLSWithBackoffAndRecovers() async throws {
        let response = HTTPURLResponse(url: URL(string: "https://example.invalid/")!,
                                       statusCode: 200, httpVersion: nil, headerFields: nil)!
        var delays: [UInt64] = []
        let result = try await BalanceService.requestWithRetry(pause: { delays.append($0) }) { attempt in
            if attempt < 2 { throw URLError(.secureConnectionFailed) }
            return (Data([42]), response)
        }
        XCTAssertEqual(delays, [650_000_000, 1_600_000_000])
        XCTAssertEqual(result.0, Data([42]))
    }

    func testCodexFailureLimitsAndAccountIsolation() async {
        for (code, count) in [(URLError.Code.secureConnectionFailed, 3), (.timedOut, 2),
                              (.serverCertificateUntrusted, 1), (.serverCertificateHasBadDate, 1),
                              (.userAuthenticationRequired, 1), (.cancelled, 1)] {
            var requests = 0
            do {
                _ = try await BalanceService.requestWithRetry(pause: { _ in }) { _ in
                    requests += 1
                    throw URLError(code)
                }
                XCTFail("Failure should propagate")
            } catch {
                XCTAssertEqual(requests, count)
                XCTAssertEqual(BalanceService.mayReuseCodexReading(error: error, previousAccount: "a", account: "a"), count > 1)
                XCTAssertFalse(BalanceService.mayReuseCodexReading(error: error, previousAccount: "a", account: "b"))
                XCTAssertFalse(BalanceService.mayReuseCodexReading(error: error, previousAccount: nil, account: "a"))
            }
        }
    }

    func testCodexHTTPStatusPolicy() async {
        for status in [401, 403, 429, 503] {
            var requests = 0
            let response = HTTPURLResponse(url: URL(string: "https://example.invalid/")!,
                                           statusCode: status, httpVersion: nil, headerFields: nil)!
            do {
                _ = try await BalanceService.requestWithRetry(pause: { _ in }) { _ in
                    requests += 1
                    return (Data(), response)
                }
                XCTFail("HTTP failure should propagate")
            } catch {
                let temporary = status == 429 || status == 503
                XCTAssertEqual(requests, status == 503 ? 2 : 1)
                XCTAssertEqual(BalanceService.mayReuseCodexReading(error: error, previousAccount: "a", account: "a"), temporary)
            }
        }
    }

    func testCodexReadingAgesAndExpiresAtReset() {
        let start = Date(timeIntervalSinceReferenceDate: 500)
        func stale(_ age: Double, _ reset: Double?) -> Bool {
            BalanceService.cachedReadingIsStale(updated: start, now: start.addingTimeInterval(age),
                resetDates: [nil, reset.map { start.addingTimeInterval($0) }])
        }
        XCTAssertFalse(stale(59, nil))
        XCTAssertTrue(stale(60, nil))
        XCTAssertTrue(stale(15, 10))
        XCTAssertFalse(stale(15, 30))
    }

    func testCodexConnectionReuseAndReplacement() async {
        let pool = CodexConnection()
        let first = await pool.session(for: "a", configuration: .ephemeral, reconnect: false)
        let next = await pool.session(for: "a", configuration: .ephemeral, reconnect: false)
        let retry = await pool.session(for: "a", configuration: .ephemeral, reconnect: true)
        let other = await pool.session(for: "b", configuration: .ephemeral, reconnect: false)
        let proxy = URLSessionConfiguration.ephemeral
        proxy.connectionProxyDictionary = ["HTTPEnable": 1]
        let changed = await pool.session(for: "b", configuration: proxy, reconnect: false)
        XCTAssertTrue(first === next)
        XCTAssertFalse(next === retry)
        XCTAssertFalse(retry === other)
        XCTAssertFalse(other === changed)
        XCTAssertNil(next.configuration.urlCache)
        XCTAssertNil(next.configuration.httpCookieStorage)
        XCTAssertNil(next.configuration.urlCredentialStorage)
    }

    func testTenColorStepsUseExpectedBoundaries() {
        XCTAssertEqual(BalanceService.tenStepIndex(value: -1, max: 100), 0)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 0, max: 100), 0)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 9.99, max: 100), 0)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 10, max: 100), 0)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 89.99, max: 100), 8)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 90, max: 100), 8)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 100, max: 100), 9)
        XCTAssertEqual(BalanceService.tenStepIndex(value: 120, max: 100), 9)
    }

    func testBalanceIncreaseResetsScaleToCurrentBalance() {
        XCTAssertEqual(
            BalanceService.updatedDeepSeekScale(current: 80, previous: 40, scaleMax: 100),
            80
        )
    }

    func testBalanceDecreaseKeepsExistingScale() {
        XCTAssertEqual(
            BalanceService.updatedDeepSeekScale(current: 30, previous: 40, scaleMax: 80),
            80
        )
    }

    func testFirstPositiveBalanceInitializesScale() {
        XCTAssertEqual(
            BalanceService.updatedDeepSeekScale(current: 25, previous: -1.3, scaleMax: nil),
            25
        )
    }

    func testRefreshIntervalOptionsAndDefault() {
        XCTAssertEqual(BalanceService.allowedRefreshIntervals, [15, 30, 60, 120, 300])
        XCTAssertEqual(BalanceService.normalizedRefreshInterval(nil), 120)
        XCTAssertEqual(BalanceService.normalizedRefreshInterval(30), 30)
        XCTAssertEqual(BalanceService.normalizedRefreshInterval(999), 999)
        XCTAssertEqual(BalanceService.normalizedRefreshInterval(1), 120)
        XCTAssertEqual(BalanceService.normalizedRefreshInterval(100_000), 120)
    }

    func testVolcSubscriptionPrefersWeeklyForMenuBar() {
        let summary = VolcPlanSummary(items: [
            VolcPlanItem(
                product: "CodingPlan",
                edition: "personal",
                tier: "pro",
                subscribed: true,
                periods: [
                    VolcPlanPeriod(label: "5h", used: 20, total: 100, percent: 20, resetAt: nil),
                    VolcPlanPeriod(label: "weekly", used: 35, total: 100, percent: 35, resetAt: nil)
                ]
            )
        ])
        XCTAssertEqual(summary.primaryPeriod?.label, "weekly")
        XCTAssertEqual(summary.primaryPeriod?.remainingPercent, 65)
        XCTAssertTrue(BalanceService.hasFiveHourQuota(
            provider: .volcengine,
            codexSummary: nil,
            volcPlanSummary: summary
        ))
        XCTAssertFalse(BalanceService.hasFiveHourQuota(
            provider: .deepseek,
            codexSummary: nil,
            volcPlanSummary: summary
        ))
    }

    func testCodexFiveHourDisplayAvailabilityFollowsReturnedLimit() {
        let summary = CodexSummary(
            planType: "plus",
            weeklyRemaining: 80,
            weeklyResetAt: nil,
            fiveHourRemaining: 60,
            fiveHourResetAt: nil,
            limitReached: false,
            lastUpdated: nil
        )
        XCTAssertTrue(BalanceService.hasFiveHourQuota(
            provider: .codex,
            codexSummary: summary,
            volcPlanSummary: nil
        ))
        XCTAssertFalse(BalanceService.hasFiveHourQuota(
            provider: .codex,
            codexSummary: nil,
            volcPlanSummary: nil
        ))
    }

    func testProviderDescriptionsMatchVerifiedCapability() {
        XCTAssertTrue(Provider.kimi.queryAvailabilityDescription.contains("API Key"))
        XCTAssertTrue(Provider.claude.queryAvailabilityDescription.contains("组织管理员"))
        XCTAssertTrue(Provider.gemini.queryAvailabilityDescription.contains("AI Studio"))
        XCTAssertTrue(Provider.openai.queryAvailabilityDescription.contains("Costs API"))
        XCTAssertTrue(Provider.openrouter.queryAvailabilityDescription.contains("Management Key"))
        XCTAssertTrue(Provider.siliconflow.queryAvailabilityDescription.contains("总余额"))
        XCTAssertTrue(Provider.zhipu.queryAvailabilityDescription.contains("Chrome"))
        XCTAssertTrue(Provider.antigravity.queryAvailabilityDescription.contains("Antigravity"))
        XCTAssertTrue(Provider.qoder.queryAvailabilityDescription.contains("Qoder"))
    }

    func testOnlyActuallyQueryableProvidersAppearInSettings() {
        XCTAssertEqual(
            Provider.queryableCases,
            [
                .deepseek, .volcengine, .codex, .claude, .gemini, .kimi, .qwen, .doubao,
                .zhipu, .minimax, .openai, .openrouter, .siliconflow, .antigravity, .workbuddy, .qoder
            ]
        )
        XCTAssertTrue(Provider.kimi.supportsQuotaQuery)
        XCTAssertTrue(Provider.claude.supportsQuotaQuery)
        XCTAssertTrue(Provider.doubao.supportsQuotaQuery)
        XCTAssertTrue(Provider.zhipu.supportsQuotaQuery)
        XCTAssertTrue(Provider.antigravity.supportsQuotaQuery)
        XCTAssertTrue(Provider.qoder.supportsQuotaQuery)
        XCTAssertTrue(Provider.kimi.requiresAccountSetupForDisplay)
        XCTAssertTrue(Provider.gemini.requiresAccountSetupForDisplay)
        XCTAssertTrue(Provider.openrouter.requiresAccountSetupForDisplay)
        XCTAssertFalse(Provider.codex.requiresAccountSetupForDisplay)
        XCTAssertFalse(Provider.zhipu.requiresAccountSetupForDisplay)
        XCTAssertFalse(Provider.antigravity.requiresAccountSetupForDisplay)
        XCTAssertFalse(Provider.qoder.requiresAccountSetupForDisplay)
    }

    func testDoubaoQuotaReaderParsesOfficialQuotaResponse() throws {
        let response = try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "data": [
                "current_subscription": ["display": ["short_name": "标准套餐"]],
                "window_limit_section": [
                    "window_limit_groups": [[
                        "window_limits": [
                            ["window_type": 1, "used_percent": 8, "end_time": 1_800_000_000_000],
                            ["window_type": 2, "used_percent": 3, "end_time": 1_800_600_000_000]
                        ]
                    ]]
                ]
            ]
        ])
        let summary = try DoubaoQuotaReader.parseQuotaResponse(
            response,
            now: Date(timeIntervalSince1970: 1_700_000_000)
        )

        XCTAssertEqual(summary.planName, "标准套餐")
        XCTAssertEqual(summary.currentPeriod, "92%")
        XCTAssertEqual(summary.lastSevenDays, "97%")
        XCTAssertEqual(summary.menuBarTitle, "92%")
        XCTAssertEqual(summary.currentPeriodRemaining, 92)
        XCTAssertEqual(summary.lastSevenDaysRemaining, 97)
        XCTAssertNotNil(summary.resetHint)
    }

    func testDoubaoQuotaReaderRejectsIncompleteOfficialResponse() throws {
        let response = try JSONSerialization.data(withJSONObject: [
            "code": 0,
            "data": ["window_limit_section": ["window_limit_groups": []]]
        ])
        XCTAssertThrowsError(try DoubaoQuotaReader.parseQuotaResponse(response))
    }

    func testZhipuQuotaReaderParsesScopedNewUserResourcePackages() throws {
        let response = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "total": 4,
            "rows": [
                [
                    "resourcePackageName": "【新用户专享】200万通用模型推理资源包",
                    "type": "give", "status": "EFFECTIVE",
                    "suitableScene": "适用于所有按tokens计费的基础模型推理",
                    "tokenBalance": 2_000_000, "availableBalance": 1_500_000,
                    "consumeType": "TOKENS", "tokenPurpose": "MODEL",
                    "packageExpirationTime": "2026-11-30 10:50:28"
                ],
                [
                    "resourcePackageName": "【新用户专享】600万GLM-4.6V资源包",
                    "type": "give", "status": "EFFECTIVE",
                    "suitableScene": "适用于glm-4.6v模型的推理",
                    "tokenBalance": 6_000_000, "availableBalance": 6_000_000,
                    "consumeType": "TOKENS", "tokenPurpose": "MODEL",
                    "packageExpirationTime": "2026-11-30 10:50:28"
                ],
                [
                    "resourcePackageName": "【新用户专享】1200万GLM-4.5-Air资源包",
                    "type": "give", "status": "EFFECTIVE",
                    "suitableScene": "适用于glm-4.5-air模型的推理",
                    "tokenBalance": 12_000_000, "availableBalance": 12_000_000,
                    "consumeType": "TOKENS", "tokenPurpose": "MODEL",
                    "packageExpirationTime": "2026-11-30 10:50:28"
                ],
                [
                    "resourcePackageName": "【新用户专享】100次搜索资源包",
                    "type": "give", "status": "EFFECTIVE",
                    "suitableScene": "适用于搜索模型的推理",
                    "tokenBalance": 100, "availableBalance": 80,
                    "consumeType": "TIMES", "tokenPurpose": "MODEL",
                    "packageExpirationTime": "2026-11-30 10:50:28"
                ]
            ]
        ])
        let summary = try ZhipuQuotaReader.parseQuotaResponse(response)

        XCTAssertEqual(summary.packages.count, 4)
        XCTAssertEqual(summary.tokenTotal, 20_000_000)
        XCTAssertEqual(summary.tokenAvailable, 19_500_000)
        XCTAssertEqual(summary.menuBarTitle, "1950万")
        XCTAssertEqual(summary.fractionRemaining, 0.975)
        XCTAssertEqual(summary.rows.first(where: { $0.0 == "Token 包合计" })?.1, "1950万 / 2000万 tokens")
        XCTAssertEqual(summary.rows.first(where: { $0.0 == "最早到期" })?.1, "2026-11-30 10:50")
    }

    func testZhipuQuotaReaderParsesAccountBalance() throws {
        let response = try JSONSerialization.data(withJSONObject: [
            "code": 200,
            "data": ["availableBalance": "12.50", "giveAmount": 2]
        ])
        let balance = try ZhipuQuotaReader.parseFinanceResponse(response)
        XCTAssertEqual(balance.availableBalance, 12.5)
        XCTAssertEqual(balance.giftBalance, 2)
    }

    func testStatusItemWidthShrinksAndRemainsBounded() {
        XCTAssertEqual(AppDelegate.initialStatusItemWidth, 52)
        XCTAssertEqual(AppDelegate.statusItemAutosaveName, "APIQuotaDashboardQuotaV3")
        XCTAssertEqual(AppDelegate.statusItemBaselineOffset, 0)
        XCTAssertEqual(AppDelegate.statusItemLength(contentWidth: 1), 18)
        XCTAssertEqual(AppDelegate.statusItemLength(contentWidth: 20.2), 23)
        XCTAssertEqual(AppDelegate.statusItemLength(contentWidth: 200), 96)
    }

    func testAllApplicationIconAppearancesRemainAvailable() {
        XCTAssertEqual(
            Set(IconAppearance.allCases.map(\.rawValue)),
            Set(["white", "black", "transparent", "system"])
        )
    }

    func testProxyParserAcceptsSupportedFormats() {
        let socks = ProxySettings.parse("socks5://127.0.0.1:1080")
        XCTAssertEqual(socks?.host, "127.0.0.1")
        XCTAssertEqual(socks?.port, 1080)
        XCTAssertEqual(socks?.type, "socks5")

        let implicit = ProxySettings.parse("proxy.example.com:7890")
        XCTAssertEqual(implicit?.host, "proxy.example.com")
        XCTAssertEqual(implicit?.type, "socks5")

        let http = ProxySettings.parse("https://localhost:8443")
        XCTAssertEqual(http?.type, "http")
    }

    func testProxyParserRejectsUnsafeOrAmbiguousFormats() {
        XCTAssertNil(ProxySettings.parse(""))
        XCTAssertNil(ProxySettings.parse("ftp://localhost:21"))
        XCTAssertNil(ProxySettings.parse("http://localhost"))
        XCTAssertNil(ProxySettings.parse("http://user:password@localhost:8080"))
        XCTAssertNil(ProxySettings.parse("http://localhost:70000"))
        XCTAssertNil(ProxySettings.parse("http://localhost:8080/path"))
    }

    func testRefreshCoalescingAllowsOnlyForcedReplacement() {
        XCTAssertTrue(BalanceService.shouldStartRefresh(isRefreshing: false, force: false))
        XCTAssertFalse(BalanceService.shouldStartRefresh(isRefreshing: true, force: false))
        XCTAssertTrue(BalanceService.shouldStartRefresh(isRefreshing: true, force: true))
    }

    func testStaleFetchResultsAreRejected() {
        XCTAssertTrue(BalanceService.shouldApplyFetchResult(
            requestedProvider: .deepseek,
            currentProvider: .deepseek,
            generation: 4,
            currentGeneration: 4
        ))
        XCTAssertFalse(BalanceService.shouldApplyFetchResult(
            requestedProvider: .deepseek,
            currentProvider: .codex,
            generation: 4,
            currentGeneration: 4
        ))
        XCTAssertFalse(BalanceService.shouldApplyFetchResult(
            requestedProvider: .deepseek,
            currentProvider: .deepseek,
            generation: 3,
            currentGeneration: 4
        ))
    }

    func testErrorSanitizerRemovesCommonSecretShapes() {
        let raw = "Authorization: Bearer sk-proj-abcdefghijklmnop\napi_key=secret-value"
        let safe = BalanceService.sanitizedErrorMessage(raw)
        XCTAssertFalse(safe.contains("abcdefghijklmnop"))
        XCTAssertFalse(safe.contains("secret-value"))
        XCTAssertTrue(safe.contains("已隐藏"))
        XCTAssertFalse(safe.contains("\n"))
    }

    func testHTTPErrorMessagesAreActionableAndSanitized() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "error": ["message": "bad Bearer sk-test-abcdefghijkl"]
        ])
        let message = BalanceService.httpErrorMessage(statusCode: 401, data: data)
        XCTAssertTrue(message.contains("凭证无效"))
        XCTAssertFalse(message.contains("abcdefghijkl"))
        XCTAssertEqual(
            BalanceService.httpErrorMessage(statusCode: 429, data: Data()),
            "请求过于频繁，请稍后重试"
        )
    }

    func testTransientNetworkFailuresAreRetryable() {
        XCTAssertTrue(BalanceService.isTransientNetworkError(URLError(.timedOut)))
        XCTAssertTrue(BalanceService.isTransientNetworkError(URLError(.networkConnectionLost)))
        XCTAssertFalse(BalanceService.isTransientNetworkError(URLError(.userAuthenticationRequired)))
        XCTAssertFalse(BalanceService.isTransientNetworkError(NSError(domain: "test", code: 1)))
    }

    func testRelativeFreshnessDescriptionsUseReadableBuckets() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(BalanceService.relativeAgeDescription(since: now, now: now), "刚刚")
        XCTAssertEqual(BalanceService.relativeAgeDescription(since: now.addingTimeInterval(-45), now: now), "45 秒前")
        XCTAssertEqual(BalanceService.relativeAgeDescription(since: now.addingTimeInterval(-125), now: now), "2 分钟前")
        XCTAssertEqual(BalanceService.relativeAgeDescription(since: now.addingTimeInterval(-7_300), now: now), "2 小时前")
    }

    func testProviderShortNamesAndOfficialDashboardsAreAvailable() {
        for provider in Provider.queryableCases {
            XCTAssertFalse(provider.shortName.isEmpty)
            XCTAssertEqual(provider.dashboardURL?.scheme, "https")
        }
    }

    func testMenuBarDisplayModesRemainStableForConfigCompatibility() {
        XCTAssertEqual(MenuBarDisplayMode.allCases.map(\.rawValue), ["value_only", "provider_and_value"])
        XCTAssertEqual(MenuBarDisplayMode.valueOnly.displayName, "仅显示额度")
    }

    func testMenuBarQuotaDisplayModesAndFallbacks() {
        XCTAssertEqual(
            MenuBarQuotaDisplayMode.allCases.map(\.rawValue),
            ["five_hour_only", "total_only", "all"]
        )
        XCTAssertEqual(
            BalanceService.quotaLineValues(total: "82%", fiveHour: "64%", mode: .all),
            ["82%", "64%"]
        )
        XCTAssertEqual(
            BalanceService.quotaLineValues(total: "82%", fiveHour: "64%", mode: .fiveHourOnly),
            ["64%"]
        )
        XCTAssertEqual(
            BalanceService.quotaLineValues(total: "82%", fiveHour: "64%", mode: .totalOnly),
            ["82%"]
        )
        XCTAssertEqual(
            BalanceService.quotaLineValues(total: "82%", fiveHour: nil, mode: .fiveHourOnly),
            ["82%"]
        )
    }

    func testLogRotationHasBoundedSize() {
        XCTAssertEqual(BalanceService.maximumLogSize, 512 * 1_024)
    }

    func testAntigravityQuotaReaderParsesQuotaSummaryResponse() throws {
        let json: [String: Any] = [
            "userStatus": [
                "userEmail": "demo@example.com",
                "userTier": "Google AI Pro"
            ],
            "groups": [
                [
                    "displayName": "Gemini Models",
                    "description": "Gemini models rate limits",
                    "buckets": [
                        [
                            "bucketId": "gemini-5h",
                            "displayName": "5-hour limit",
                            "remainingFraction": 0.85,
                            "resetTime": "2026-09-02T20:00:00Z"
                        ],
                        [
                            "bucketId": "gemini-weekly",
                            "displayName": "Weekly limit",
                            "remainingFraction": 0.95,
                            "resetTime": "2026-09-07T00:00:00Z"
                        ]
                    ]
                ],
                [
                    "displayName": "Claude and GPT models",
                    "description": "Third party models",
                    "buckets": [
                        [
                            "bucketId": "claude-session",
                            "displayName": "Session limit",
                            "remainingFraction": 0.70,
                            "resetTime": "2026-09-02T21:00:00Z"
                        ],
                        [
                            "bucketId": "claude-weekly",
                            "displayName": "Weekly limit",
                            "remainingFraction": 0.80,
                            "resetTime": "2026-09-07T00:00:00Z"
                        ]
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let summary = try AntigravityQuotaReader.parseQuotaSummaryResponse(data)

        XCTAssertEqual(summary.planName, "Google AI Pro")
        XCTAssertEqual(summary.userEmail, "demo@example.com")
        XCTAssertEqual(summary.geminiFiveHourRemaining, 85)
        XCTAssertEqual(summary.geminiWeeklyRemaining, 95)
        XCTAssertEqual(summary.claudeFiveHourRemaining, 70)
        XCTAssertEqual(summary.claudeWeeklyRemaining, 80)
        XCTAssertEqual(summary.primaryFiveHourRemaining, 85)
        XCTAssertEqual(summary.primaryWeeklyRemaining, 95)
        XCTAssertEqual(summary.menuBarTitle, "85%")
        XCTAssertFalse(summary.limitReached)
        XCTAssertNotNil(summary.geminiFiveHourResetAt)
        XCTAssertNotNil(summary.geminiWeeklyResetAt)

        let rows = Dictionary(uniqueKeysWithValues: summary.rows)
        XCTAssertEqual(rows["Gemini 5小时剩余"], "85%")
        XCTAssertEqual(rows["Gemini 每周剩余"], "95%")
        XCTAssertEqual(rows["Claude/GPT 5小时剩余"], "70%")
        XCTAssertEqual(rows["Claude/GPT 每周剩余"], "80%")
    }

    func testAntigravityQuotaReaderParsesGetUserStatusFallback() throws {
        let json: [String: Any] = [
            "userStatus": [
                "userEmail": "demo@example.com",
                "userTier": "Free Tier",
                "cascadeModelConfigData": [
                    "clientModelConfigs": [
                        "gemini-2.5-pro": [
                            "quotaInfo": [
                                "remainingFraction": 0.60,
                                "resetTime": "2026-09-02T18:00:00Z"
                            ]
                        ]
                    ]
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let summary = try AntigravityQuotaReader.parseQuotaSummaryResponse(data)

        XCTAssertEqual(summary.planName, "Free Tier")
        XCTAssertEqual(summary.userEmail, "demo@example.com")
        XCTAssertEqual(summary.geminiFiveHourRemaining, 60)
        XCTAssertEqual(summary.primaryFiveHourRemaining, 60)
        XCTAssertEqual(summary.menuBarTitle, "60%")
    }

    func testAntigravityFiveHourDisplayAvailabilityFollowsReturnedLimit() {
        let summary = AntigravityQuotaSummary(
            planName: "Pro",
            userEmail: "test@example.com",
            groups: [],
            geminiFiveHourRemaining: 75,
            geminiFiveHourResetAt: Date(),
            geminiWeeklyRemaining: 90,
            geminiWeeklyResetAt: Date()
        )
        XCTAssertTrue(BalanceService.hasFiveHourQuota(
            provider: .antigravity,
            codexSummary: nil,
            volcPlanSummary: nil,
            doubaoSummary: nil,
            antigravitySummary: summary
        ))
        XCTAssertFalse(BalanceService.hasFiveHourQuota(
            provider: .antigravity,
            codexSummary: nil,
            volcPlanSummary: nil,
            doubaoSummary: nil,
            antigravitySummary: nil
        ))
    }

    func testAntigravityQuotaReaderRejectsInvalidResponse() throws {
        let invalidData = try JSONSerialization.data(withJSONObject: ["invalid": true])
        XCTAssertThrowsError(try AntigravityQuotaReader.parseQuotaSummaryResponse(invalidData))
    }

    func testAntigravityQuotaReaderParsesQuotaSummaryResponseNestedInResponseEnvelope() throws {
        let jsonStr = """
        {"response":{"groups":[{"displayName":"Gemini Models","description":"Models within this group: Gemini Flash, Gemini Pro","buckets":[{"bucketId":"gemini-weekly","displayName":"Weekly Limit Remaining","description":"You have used some of your weekly limit, it will fully refresh in 6 days, 23 hours.","window":"weekly","remainingFraction":0.9402433,"resetTime":"2026-09-09T08:33:25Z"},{"bucketId":"gemini-5h","displayName":"Five Hour Limit Remaining","description":"You have used some of your 5-hour limit, it will fully refresh in 4 hours, 35 minutes.","window":"5h","remainingFraction":0.6414602,"resetTime":"2026-09-02T13:33:25Z"}]},{"displayName":"Claude and GPT models","description":"Models within this group: Claude Opus, Claude Sonnet, GPT-OSS","buckets":[{"bucketId":"3p-weekly","displayName":"Weekly Limit Remaining","window":"weekly","remainingFraction":1,"resetTime":"2026-09-09T08:57:35Z"},{"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","window":"5h","remainingFraction":1,"resetTime":"2026-09-02T13:57:35Z"}]}],"description":"Within each group, models share a weekly limit and a 5-hour limit."}}
        """
        let data = jsonStr.data(using: .utf8)!
        let summary = try AntigravityQuotaReader.parseQuotaSummaryResponse(data)

        XCTAssertEqual(summary.groups.count, 2)
        XCTAssertEqual(Int(round(summary.geminiFiveHourRemaining ?? 0)), 64)
        XCTAssertEqual(Int(round(summary.geminiWeeklyRemaining ?? 0)), 94)
        XCTAssertEqual(summary.claudeFiveHourRemaining, 100)
        XCTAssertEqual(summary.claudeWeeklyRemaining, 100)
        XCTAssertEqual(Int(round(summary.primaryFiveHourRemaining ?? 0)), 64)
        XCTAssertEqual(Int(round(summary.primaryWeeklyRemaining ?? 0)), 94)
        XCTAssertEqual(summary.menuBarTitle, "64%")
    }
}

final class RefreshSafetyTests: XCTestCase {
    private func command(_ script: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        return process
    }

    func testLargeOutputAndErrorStreams() async throws {
        let child = command("head -c 500000 /dev/zero >&2; head -c 500000 /dev/zero")
        let data = try await BalanceService.runCommand(child, timeout: 5)
        XCTAssertEqual(data.count, 500000)
    }

    func testTimeoutAndRecovery() async throws {
        let child = command("trap '' TERM; exec sleep 15")
        do {
            _ = try await BalanceService.runCommand(child, timeout: 0.2)
            XCTFail()
        } catch {
            XCTAssertEqual((error as NSError).code, 408)
        }
        let data = try await BalanceService.runCommand(command("printf ok"), timeout: 2)
        XCTAssertEqual(data, Data("ok".utf8))
    }

    func testCancelChild() async throws {
        let child = command("exec sleep 15")
        let task = Task.detached { try await BalanceService.runCommand(child, timeout: 5) }
        try await Task.sleep(nanoseconds: 150_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }

    func testCooldownIsolationAndExpiry() async throws {
        let pool = BalanceService.Cooldowns()
        let url = URL(string: "https://example.invalid")!
        var clock = Date()
        var sent = 0
        for scope in ["a", "a", "b", "a"] {
            do {
                _ = try await BalanceService.requestWithRetry(cooldowns: pool, scope: scope, now: { clock }) { _ in
                    sent += 1
                    return (Data(), HTTPURLResponse(url: url, statusCode: sent == 1 ? 429 : 200,
                        httpVersion: nil, headerFields: ["Retry-After": "60"])!)
                }
                XCTAssertTrue(scope == "b" || sent == 3)
            } catch {
                XCTAssertEqual(sent, 1)
                XCTAssertTrue(error.localizedDescription.contains("后可刷新"))
            }
            if scope == "b" { clock.addTimeInterval(60) }
        }
        XCTAssertEqual(sent, 3)
    }

    func testBackoffAndHTTPDate() async {
        let pool = BalanceService.Cooldowns()
        var now = Date(timeIntervalSince1970: 0)
        for seconds in [30,60,120,240,300,300] {
            let end = await pool.record("a", code: 429, header: "bad", now: now)
            XCTAssertEqual(end.timeIntervalSince(now), Double(seconds))
            now = end
        }
        await pool.clear("a")
        let reset = await pool.record("a", code: 429, header: nil, now: now)
        XCTAssertEqual(reset.timeIntervalSince(now), 30)
        let end = await pool.record("b", code: 503, header: "Thu, 01 Jan 1970 00:01:00 GMT", now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(end.timeIntervalSince1970, 60)
    }
}

final class CodexParsingTests: XCTestCase {
    func testSwappedWindowsAndReset() throws {
        let json = #"{"plan_type":"test","rate_limit":{"primary_window":{"limit_window_seconds":18000,"used_percent":20,"reset_at":123},"secondary_window":{"limit_window_seconds":604800,"used_percent":40}}}"#
        let result = try CodexSummary.parse(Data(json.utf8))
        XCTAssertEqual(result.weeklyRemaining, 60)
        XCTAssertEqual(result.fiveHourRemaining, 80)
        XCTAssertEqual(result.fiveHourResetAt, Date(timeIntervalSince1970: 123))
        XCTAssertEqual(result.planType, "test")
    }

    func testMissingWindowsAreNotZeroBalance() {
        XCTAssertThrowsError(try CodexSummary.parse(Data("{}".utf8)))
    }
}

final class ReliabilityTests: XCTestCase {
    func testProxyAndAdaptivePolling() {
        let error = NSError(domain: "kCFErrorDomainCFNetwork", code: 310)
        XCTAssertTrue(BalanceService.mayReuseCodexReading(error: error, previousAccount: "a", account: "a"))
        XCTAssertFalse(BalanceService.mayReuseCodexReading(error: error, previousAccount: "a", account: "b"))
        XCTAssertEqual([0,3,6,12].map { BalanceService.interval(base: 15, adaptive: true, unchanged: $0, failures: 0) }, [15,60,120,300])
        XCTAssertEqual(BalanceService.interval(base: 15, adaptive: false, unchanged: 20, failures: 0), 15)
        XCTAssertEqual(BalanceService.interval(base: 15, adaptive: true, unchanged: 0, failures: 2), 60)
    }

    func testInvalidWindows() throws {
        for window in [#"{"limit_window_seconds":18000}"#, #"{"limit_window_seconds":86400,"used_percent":20}"#] {
            XCTAssertThrowsError(try CodexSummary.parse(Data(#"{"rate_limit":{"primary_window":\#(window)}}"#.utf8)))
        }
        let data = Data(#"{"rate_limit":{"primary_window":{"limit_window_seconds":18000,"used_percent":100,"reset_after_seconds":60}}}"#.utf8)
        let summary = try CodexSummary.parse(data)
        XCTAssertEqual(summary.fiveHourRemaining, 0)
        XCTAssertEqual(try XCTUnwrap(summary.fiveHourResetAt).timeIntervalSinceNow, 60, accuracy: 2)
    }

    func testRecoverAndProtectConfig() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"provider":"codex","enabled_providers":["codex","unknown"],"icon_appearance":"bad","refresh_interval_seconds":15,"custom":1}"#.utf8).write(to: url)
        var cfg = AppConfig.load(from: url)
        XCTAssertEqual(cfg.provider, .codex)
        XCTAssertEqual(cfg.enabledProviders, [.codex])
        XCTAssertEqual(cfg.refreshIntervalSeconds, 15)
        cfg.scales = ["a": .init(previous: 3, peak: 4), "b": .init(previous: 1, peak: 9)]
        XCTAssertTrue(cfg.save(to: url))
        XCTAssertEqual(AppConfig.load(from: url).scales?["b"]?.peak, 9)
        XCTAssertTrue(try String(contentsOf: url).contains("custom"))
        try Data([0]).write(to: url)
        XCTAssertFalse(cfg.save(to: url))
        XCTAssertEqual(try Data(contentsOf: url), Data([0]))
    }

    func testProviderValidation() throws {
        XCTAssertNil(BalanceService.validWorkspace("  "))
        XCTAssertNil(BalanceService.validWorkspace("invalid/path"))
        XCTAssertEqual(BalanceService.validWorkspace(" ws-123 "), "ws-123")
        XCTAssertNil(BalanceService.planBalances(["status":["code":9], "remaining": 10] as [String:Any]))
        XCTAssertEqual(BalanceService.planBalances(["model_remains":[["current_interval_remaining_count":0]]])?.first?.1,"0")
        XCTAssertEqual(try BalanceService.claudeTokens([["results":[["total_tokens":20,"input_tokens":12,"output_tokens":8]]]]),20)
        XCTAssertEqual(try BalanceService.claudeTokens([["results":[["uncached_input_tokens":2,"cache_read_input_tokens":3,"output_tokens":5]]]]),10)
    }
}

extension ReliabilityTests {
    func testSessionRequestErrors() async throws {
        for code in [401, 403, 429, 503] {
            let response = HTTPURLResponse(url: URL(string:"https://example.invalid")!,statusCode:code,httpVersion:nil,headerFields:["Retry-After":"45"])!
            do {
                let (_, received) = try await BalanceService.requestWithRetry(passClientErrors: true) { _ in (Data(), response) }
                XCTAssertEqual(received.statusCode, code)
                XCTAssertTrue(code == 401 || code == 403)
            } catch let failure as BalanceService.HTTPFailure {
                XCTAssertEqual(failure.code, code)
                XCTAssertNotNil(failure.retryAt)
                XCTAssertTrue(code == 429 || code == 503)
            }
        }
    }
}
