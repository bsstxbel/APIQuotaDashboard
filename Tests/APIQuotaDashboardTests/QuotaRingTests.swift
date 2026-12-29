import AppKit
import XCTest
@testable import APIQuotaDashboard

final class QuotaRingTests: XCTestCase {
    func testNoPercentOrFailurePlaceholders() {
        let dual = QuotaRing(content: .dual(72,38), symbol: .diamond, description: "周剩余 72% · 5 小时剩余 38%")
        XCTAssertEqual(dual.readings, ["72","38"])
        XCTAssertTrue(dual.description.contains("38%"))
        XCTAssertEqual(QuotaRing(content: .single("90%",90), symbol: .label("周"), description: "").readings, ["90"])
        XCTAssertTrue(QuotaRing(content: .failed, symbol: .diamond, description: "").readings.isEmpty)
        XCTAssertTrue(QuotaRing(content: .loading, symbol: .diamond, description: "").readings.isEmpty)
    }

    func testEachArcUsesItsOwnRemainingQuota() {
        for dark in [true, false] {
            let palette = QuotaPalette(dark: dark)
            let low = palette.dual(8, 72)
            let high = palette.dual(90, 72)
            XCTAssertNotEqual(low.upper, high.upper)
            XCTAssertEqual(low.lower, high.lower)
            XCTAssertEqual(low.lower, palette.dual(72, 8).upper)
            XCTAssertNotEqual(low.diamond, palette.dual(72, 8).diamond)
            XCTAssertEqual(palette.tint(-3), palette.tint(0))
            XCTAssertEqual(palette.tint(104), palette.tint(100))
            XCTAssertEqual(palette.tint(0), palette.tint(10))
            XCTAssertGreaterThan(palette.tint(10).redComponent, palette.tint(10).greenComponent)
            XCTAssertGreaterThan(palette.tint(10).redComponent, palette.tint(10).blueComponent)
            XCTAssertEqual(Set((0...100).map { palette.tint(Double($0)) }).count, 10)
            for n in 1...100 {
                XCTAssertEqual(QuotaPalette.band(Double(n)), (n - 1) / 10)
            }
            for boundary in stride(from: 10.0, through: 90.0, by: 10.0) {
                XCTAssertEqual(palette.tint(boundary), palette.tint(boundary + 0.4))
                XCTAssertNotEqual(palette.tint(boundary), palette.tint(boundary + 0.6))
            }
        }
    }

    func testHueRunsFromRedThroughYellowToGreen() {
        for dark in [true, false] {
            let palette = QuotaPalette(dark: dark)
            let hues = (1...10).map { palette.tint(Double($0 * 10)).hueComponent * 360 }
            for (a, b) in zip(hues, hues.dropFirst()) {
                XCTAssertLessThan(a, b)
            }
            XCTAssertLessThan(hues[0], 10)
            XCTAssertTrue((45...60).contains(hues[4]))
            XCTAssertTrue((110...170).contains(hues[9]))
        }
    }

    func testDiamondFavorsUpperArcAndLiftsBrightnessWithoutChangingHue() {
        for dark in [true, false] {
            let palette = QuotaPalette(dark: dark)
            let components = [\NSColor.redComponent, \NSColor.greenComponent, \NSColor.blueComponent]
            for upper in 1...10 {
                for lower in 1...10 {
                    let colors = palette.dual(Double(upper * 10), Double(lower * 10))
                    let raw = components.map { key in
                        colors.upper[keyPath: key] * 0.7 + colors.lower[keyPath: key] * 0.3
                    }
                    let peak = raw.max()!
                    let lifted = colors.diamond.brightnessComponent
                    XCTAssertGreaterThan(lifted, peak)
                    XCTAssertLessThanOrEqual(lifted, 1)
                    for (key, channel) in zip(components, raw) {
                        XCTAssertEqual(colors.diamond[keyPath: key] / lifted, channel / peak, accuracy: 0.00001)
                    }
                }
            }
            let warm = palette.dual(10, 90).diamond
            let cool = palette.dual(90, 10).diamond
            XCTAssertGreaterThan(warm.redComponent, warm.greenComponent)
            XCTAssertGreaterThan(cool.greenComponent, cool.redComponent)
        }
    }

    func testDigitsStayNeutralInNormalLowAndStaleReadings() throws {
        for dark in [true, false] {
            for (a, b, stale) in [(88.0,88.0,false), (8,8,false), (88,88,true)] {
                let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 76,
                    pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
                let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = context
                context.cgContext.scaleBy(x: 2, y: 2)
                let ring = QuotaRing(content: .dual(a,b), symbol: .diamond, description: "", stale: stale)
                ring.draw(in: NSRect(x: 0, y: 0, width: 38, height: 24), dark: dark)
                NSGraphicsContext.restoreGraphicsState()
                // The outside columns contain digits only, beyond the two arcs.
                for side in [0..<16, 60..<76] {
                    var count = 0
                    for x in side {
                        for y in 0..<48 {
                            guard let pixel = bitmap.colorAt(x: x, y: y), pixel.alphaComponent > 0.9 else { continue }
                            count += 1
                            XCTAssertEqual(pixel.redComponent, pixel.greenComponent, accuracy: 0.01)
                            XCTAssertEqual(pixel.greenComponent, pixel.blueComponent, accuracy: 0.01)
                            XCTAssertEqual(pixel.redComponent, dark ? 0.98 : 0.08, accuracy: 0.025)
                        }
                    }
                    XCTAssertGreaterThan(count, 4)
                }
            }
        }
    }

    func testDualWidthAlwaysSmallerThanLegacyCodexTitle() {
        let font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        for weekly in 0...100 {
            let legacy = ("Codex \(weekly)%" as NSString).size(withAttributes: [.font:font]).width
            for session in 0...100 {
                let item = QuotaRing(content: .dual(Double(weekly),Double(session)), symbol: .diamond, description: "")
                let width = AppDelegate.statusItemLength(contentWidth: item.contentWidth)
                XCTAssertLessThan(width, AppDelegate.statusItemLength(contentWidth: legacy))
                XCTAssertEqual(width,38 + (weekly == 100 ? 7 : 0) + (session == 100 ? 7 : 0))
            }
        }
    }
}
