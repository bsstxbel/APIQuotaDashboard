import XCTest
@testable import APIQuotaDashboard

final class BoardTests: XCTestCase {
    func testPlanRoundTrip() throws {
        let input = Data(#"{"format":1,"platforms":["codex","deepseek"],"selected":"codex","interval":300,"adaptive":true,"icon":"system","layout":"provider_and_value","period":"all","api_key":"placeholder","codex_proxy":"ignored"}"#.utf8)
        var p = try JSONDecoder().decode(DisplayPlan.self,from:input)
        try p.validate()
        let encoded = try JSONEncoder().encode(p)
        let keys = try XCTUnwrap(try JSONSerialization.jsonObject(with:encoded) as? [String:Any])
        XCTAssertEqual(Set(keys.keys),["format","platforms","selected","interval","adaptive","icon","layout","period"])
        p.platforms = [.deepseek]
        XCTAssertThrowsError(try p.validate())
        p.platforms = [.codex,.codex]
        XCTAssertThrowsError(try p.validate())
        p.platforms = [.codex]
        p.interval = 4
        XCTAssertThrowsError(try p.validate())
        p.interval = 300
        p.format = 2
        XCTAssertThrowsError(try p.validate())
    }
    func testCustomEndpoint() throws {
        var e = Endpoint(name:"test",address:"https://example.com/quota",path:"data.0.left",unit:"USD")
        _ = try e.validate()
        XCTAssertEqual(try e.parse(Data(#"{"data":[{"left":"42"}]}"#.utf8)),"42 USD")
        for entry in ["true","null","\"NaN\"","{}","[]"] {
            XCTAssertThrowsError(try e.parse(Data("{\"data\":[{\"left\":\(entry)}]}".utf8)))
        }
        let key = e.vault
        for address in ["http://example.org","https://user@example.org","https://example.org?q=1","https://example.org/#id"] {
            e.address = address
            XCTAssertNotEqual(key,e.vault)
            XCTAssertThrowsError(try e.validate())
        }
    }
    func testRelease() throws {
        XCTAssertTrue(Releases.newer("v2.10.0",than:"2.9.9"))
        for tag in ["v2.2.0","2.7.0","v3.0.0-beta","../v3.0.0"] {
            XCTAssertFalse(Releases.newer(tag,than:"2.7.0"))
        }
        let name = "APIQuotaDashboard-v3.0.0-build80.zip"
        let asset = Releases.Asset(name:name,browser_download_url:Releases.site+"download/v3.0.0/"+name,digest:"sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertNotNil(Releases.Release(tag_name:"v3.0.0",assets:[asset]).package)
        XCTAssertNil(Releases.Release(tag_name:"v4.0.0",assets:[asset]).package)
        XCTAssertTrue(asset.matches(Data()))
        XCTAssertFalse(asset.matches(Data([1])))
    }
    func testHealthWindow() {
        var state = ReadingState()
        for i in 0..<40 {
            state.started = Date()
            state.busy = true
            state.finish(i<25 ? "failed" : nil)
            state.finish(nil)
        }
        XCTAssertEqual(state.rate,"50%")
        XCTAssertEqual(state.checks.count,30)
    }
}
