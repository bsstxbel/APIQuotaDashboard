import XCTest
@testable import APIQuotaDashboard
final class OverviewTests: XCTestCase {
    func testLowestRemaining() {
        let now = Date()
        var state = ReadingState(rows:[("余额","¥2.00"),("已用","1%"),("周期剩余","82%"),("每周剩余","18.5%")],updated:now)
        XCTAssertEqual(state.lowest(at:now,interval:120),18.5)
        XCTAssertNil(state.lowest(at:now.addingTimeInterval(600),interval:120))
        state.checks = [Check(ms:100,error:"failed")]
        XCTAssertNil(state.lowest(at:now,interval:120))
        XCTAssertNil(ReadingState.percent(("余额","¥123")))
        XCTAssertNil(ReadingState.percent(("每周","未知")))
        XCTAssertNil(ReadingState.percent(("余量","105%")))
        XCTAssertEqual(ReadingState.percent(("余量","0%")),0)
    }
    func testReset() {
        let now = Date()
        let reset = now.addingTimeInterval(5400)
        XCTAssertEqual(ReadingState.countdown(to:reset,now:now),"还有 1 小时 30 分")
        XCTAssertEqual(ReadingState.countdown(to:reset,now:reset),"已到重置时间")
    }
}
