import XCTest
@testable import APIQuotaDashboard

final class UsageTests: XCTestCase {
    let now = Date()
    func testPredictionAndRecharges() {
        var t = UsageTrack(title:"test",unit:"%")
        for i in 0...3 { _ = t.record(Reading(time:now.addingTimeInterval(Double(i-3)*300),value:Double(70-i))) }
        XCTAssertEqual(t.rate(now:now),12)
        XCTAssertNil(t.rate(now:now.addingTimeInterval(1000)))
        _ = t.record(Reading(time:now.addingTimeInterval(5),value:99))
        XCTAssertNil(t.rate(now:now))
        XCTAssertEqual(t.totals(from:.distantPast,hourly:true).values.reduce(0,+),3)
    }

    func testNotifyOnceAndReset() {
        var t = UsageTrack(title:"test",unit:"%",enabled:true)
        let reset = now.addingTimeInterval(120)
        XCTAssertEqual(t.record(Reading(time:now,value:9,reset:reset)).count,2)
        XCTAssertTrue(t.record(Reading(time:now.addingTimeInterval(60),value:8,reset:reset)).isEmpty)
        XCTAssertEqual(t.record(Reading(time:reset,value:95,reset:reset.addingTimeInterval(18000))).count,1)
        XCTAssertEqual(t.totals(from:.distantPast,hourly:false).values.reduce(0,+),1)
        XCTAssertEqual(t.record(Reading(time:reset.addingTimeInterval(10),value:5)).count,1)
    }

    func testExpiryAndGaps() {
        var t = UsageTrack(title:"test",unit:"积分",enabled:true)
        let expiry = now.addingTimeInterval(1000)
        XCTAssertEqual(t.record(Reading(time:now,value:100,expiry:expiry)).count,1)
        XCTAssertTrue(t.record(Reading(time:now.addingTimeInterval(90),value:100,expiry:expiry)).isEmpty)
        _ = t.record(Reading(time:expiry,value:20))
        _ = t.record(Reading(time:expiry.addingTimeInterval(3700),value:12))
        XCTAssertEqual(t.totals(from:.distantPast,hourly:false).values.reduce(0,+),0)
        XCTAssertEqual(t.csv(from:expiry).components(separatedBy:"\r\n").count,3)
    }

    func testPersistenceIsolationAndClear() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let h = UsageHistory(directory:folder)
        for account in ["first-user","second-user"] {
            h.record(provider:.codex,account:account,metrics:[UsageMetric("5h","%",90),UsageMetric("week","%",95)],now:now)
        }
        h.flush()
        let restored = UsageHistory(directory:folder)
        XCTAssertEqual(restored.archive.tracks.count,4)
        XCTAssertFalse(try String(contentsOf:folder.appendingPathComponent("usage-v1.json")).contains("first-user"))
        restored.clear()
        XCTAssertTrue(UsageHistory(directory:folder).archive.tracks.isEmpty)
    }
}

extension UsageTests {
    func testPredictionWarningAndCSVValues() {
        var t = UsageTrack(title:"test",unit:"%",enabled:true)
        let reset = now.addingTimeInterval(6*3600)
        for i in 0...2 {
            XCTAssertTrue(t.record(Reading(time:now.addingTimeInterval(Double(i-3)*300),value:Double(60-i*4),reset:reset)).isEmpty)
        }
        XCTAssertEqual(t.record(Reading(time:now,value:48,reset:reset)).count,1)
        XCTAssertTrue(t.record(Reading(time:now.addingTimeInterval(300),value:44,reset:reset)).isEmpty)
        XCTAssertTrue(t.csv(from:now).contains(",44.0,%,4.0,个百分点,"))
    }
}

extension UsageTests {
    func testRollingGrid() {
        let cal = Calendar(identifier:.gregorian)
        for (year,month,day) in [(2024,3,1),(2026,11,2),(2027,1,1)] {
            let date = cal.date(from:DateComponents(year:year,month:month,day:day))!
            let grid = UsageGrid(track:UsageTrack(title:"test",unit:"%"),now:date,retention:90,calendar:cal)
            XCTAssertEqual(cal.component(.weekday,from:grid.dates[0]),2)
            XCTAssertTrue(grid.dates.contains(date))
            XCTAssertTrue(grid.dates.contains(grid.first))
            XCTAssertEqual(grid.dates.count,grid.weeks*7)
            XCTAssertEqual(grid.level(date),-1)
        }
    }
    func testSpikeAndHistoricalFollowUp() {
        func scenario(_ after:Double, episodes:Int, sustained:Bool = false) -> UsageTrack {
            var t = UsageTrack(title:"test",unit:"%")
            func add(_ minute:Int, _ value:Double) {
                t.points.append(Reading(time:now.addingTimeInterval(Double(minute)*60),value:value))
            }
            for day in (0..<episodes).reversed() {
                let start = -1440 * (day+1) - 15
                add(start,100); add(start+5,99); add(start+10,98); add(start+15,88)
                add(start+30,88-after); add(start+45,88-2*after)
            }
            add(-30,100); add(-15,97); add(-10,sustained ? 93 : 96); add(-5,sustained ? 89 : 95); add(0,85)
            return t
        }
        let spike = scenario(0,episodes:0).forecast(now:now)!
        XCTAssertEqual(spike.mode,"单次突增")
        XCTAssertLessThan(spike.speed,30)
        XCTAssertGreaterThan(scenario(0,episodes:0,sustained:true).rate(now:now)!,30)
        let cooled = scenario(0,episodes:4).forecast(now:now)!
        XCTAssertEqual(cooled.matches,4)
        XCTAssertLessThan(cooled.speed,spike.speed)
        XCTAssertGreaterThan(scenario(12,episodes:4).rate(now:now)!,spike.speed)
        XCTAssertNil(scenario(12,episodes:2).forecast(now:now)?.followUp)
    }
    func testMonthBoundariesAndExport() {
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = TimeZone(secondsFromGMT:28800)!
        let jan = cal.date(from:DateComponents(year:2027,month:1,day:1))!
        let feb = cal.date(byAdding:.month,value:1,to:jan)!
        var t = UsageTrack(title:"test",unit:"%")
        for (time,value) in [(jan.addingTimeInterval(-10),95),(jan,88),(jan.addingTimeInterval(86400),87),(feb,50)] {
            _ = t.record(Reading(time:time,value:Double(value)))
        }
        let grid = UsageGrid(track:t,now:feb,retention:90,calendar:cal)
        XCTAssertEqual(grid.daily.values.reduce(0,+),7)
        XCTAssertEqual(grid.level(jan),5)
        XCTAssertEqual(grid.level(jan.addingTimeInterval(86400)),0)
        XCTAssertEqual(grid.level(jan.addingTimeInterval(172800)),-1)
        let csv = t.csv(from:jan,until:feb)
        XCTAssertEqual(csv.components(separatedBy:"\r\n").count,3)
        XCTAssertTrue(csv.contains(",88.0,%,7.0,"))
        XCTAssertFalse(csv.contains(",50.0,"))
    }
}

extension UsageTests {
    func testLocalPlatformSelectionAndDailyReports() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let h = UsageHistory(directory:folder)
        h.record(provider:.codex,account:"a",metrics:[UsageMetric("5 小时","%",30),UsageMetric("每周","%",72)],now:now)
        let active = h.current
        h.record(provider:.antigravity,account:"a",metrics:[UsageMetric("Gemini 5 小时","%",50)],now:now,primary:false)
        h.record(provider:.deepseek,account:"b",metrics:[UsageMetric("余额","CNY",5)],now:now,primary:false)
        XCTAssertEqual(h.current,active)
        XCTAssertEqual(h.visibleSources(["codex","deepseek","antigravity","qoder"]),["codex","deepseek"])
        XCTAssertEqual(h.live["codex"],[active[1]])
        XCTAssertEqual(h.visibleSources(["deepseek"]),["deepseek"])
        h.invalidate("deepseek")
        XCTAssertEqual(h.visibleSources(["deepseek"]),[])
        let day = try XCTUnwrap(BalanceService.reportDay(["start_time":Int(now.timeIntervalSince1970)]))
        XCTAssertEqual(BalanceService.reportDay(["starting_at":ISO8601DateFormatter().string(from:now)]),day)
        for n in [12.0,15.0] {
            h.record(provider:.openai,account:"c",metrics:[UsageMetric("每日成本","USD",n,dailyReport:[day:n])],now:now,primary:false)
        }
        let id = try XCTUnwrap(h.live["openai"]?.first)
        let t = try XCTUnwrap(h.archive.tracks[id])
        XCTAssertEqual(t.points.count,1)
        XCTAssertNil(t.forecast(now:now))
        XCTAssertTrue(t.csv(from:day).contains(",15.0,USD"))
        XCTAssertEqual(UsageGrid(track:t,now:now,retention:90,calendar:.current).daily.values.reduce(0,+),15)
        h.flush()
        let loaded = UsageHistory(directory:folder)
        XCTAssertEqual(loaded.visibleSources(["codex","openai"]),[])
        XCTAssertEqual(loaded.archive.tracks[id]?.latest?.value,15)
    }
}
