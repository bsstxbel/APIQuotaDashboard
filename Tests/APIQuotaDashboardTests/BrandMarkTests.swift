import XCTest
import AppKit
@testable import APIQuotaDashboard

final class BrandMarkTests: XCTestCase {
    func testAllProviderMarks() throws {
        for p in Provider.allCases {
            let mark = try XCTUnwrap(BrandMark.marks[p.rawValue],p.rawValue)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data:try XCTUnwrap(mark.tiffRepresentation)))
            XCTAssertEqual(bitmap.pixelsWide,96)
            XCTAssertTrue(bitmap.hasAlpha)
            var filled = 0
            for y in stride(from:0,to:96,by:3) {
                for x in stride(from:0,to:96,by:3) {
                    if (bitmap.colorAt(x:x,y:y)?.alphaComponent ?? 0) > 0.1 { filled += 1 }
                }
            }
            XCTAssertTrue((80...930).contains(filled),p.rawValue)
        }
    }
}
