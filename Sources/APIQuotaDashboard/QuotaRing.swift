import AppKit

/// Keep units in the menu, tooltip and VoiceOver. Only the compact drawing omits %.
struct QuotaRing {
    enum Symbol: Equatable {
        case diamond, token, points, label(String)
    }
    enum Content: Equatable {
        case dual(Double, Double)
        case single(String, Double?)
        case loading, failed
    }
    let content: Content
    let symbol: Symbol
    let description: String
    var stale = false
    var numbersOnly = false

    static func number(_ value: Double) -> String {
        String(format: "%.0f", min(100, max(0, value)))
    }

    var readings: [String] {
        switch content {
        case let .dual(a,b): return [Self.number(a), Self.number(b)]
        case let .single(value,_): return [value.replacingOccurrences(of: "%", with: "")]
        case .failed, .loading: return []
        }
    }

    static let singleFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold)

    // Leave a two-digit slot even for 0–9 to keep neighbouring menu items still.
    var contentWidth: CGFloat {
        if numbersOnly, case .dual = content {
            return readings.contains("100") ? 23 : 16
        }
        switch content {
        case .dual: return readings.reduce(0) { $0 + ($1.count == 3 ? 25 : 18) }
        case .single:
            let width = (readings[0] as NSString).size(withAttributes: [.font: Self.singleFont]).width
            return 20 + ceil(width)
        case .failed, .loading: return 22
        }
    }
}

extension BalanceService {
    var quotaRing: QuotaRing {
        if errorMessage != nil && !showingCachedReading {
            return QuotaRing(content: .failed, symbol: .diamond, description: "查询失败，点按查看详情")
        }
        let lines = quotaDisplayLines
        if lines.count == 2, let a = lines[0].percentage, let b = lines[1].percentage {
            return QuotaRing(content: .dual(a,b), symbol: .diamond,
                             description: "\(lines[0].period)剩余 \(lines[0].text) · 5 小时剩余 \(lines[1].text)",
                             stale: isDataStale || showingCachedReading, numbersOnly: menuBarDisplayMode == .valueOnly)
        }
        if lines.count == 2, let fiveHour = lines.last?.percentage {
            // A token count and a percentage cannot share a pair of percentage arcs.
            let tokens = lines[0].text
            return QuotaRing(content: .single(tokens + " · " + QuotaRing.number(fiveHour), fiveHour), symbol: .token,
                             description: "剩余 \(tokens) Token · 5 小时剩余 \(lines[1].text)", stale: isDataStale || showingCachedReading)
        }
        if let line = lines.first, let p = line.percentage {
            return QuotaRing(content: .single(QuotaRing.number(p), p), symbol: .label(line.period),
                             description: "\(line.period)剩余 \(line.text)", stale: isDataStale || showingCachedReading)
        }
        var value = lines.first?.text ?? menuBarTitle
        if value == "…" || value == "!" {
            return QuotaRing(content: .loading, symbol: .diamond, description: "等待额度数据")
        }
        var percent = externalSummary?.fractionRemaining.map { $0 * 100 }
        let symbol: QuotaRing.Symbol
        var unit = ""
        switch provider {
        case .deepseek:
            unit = self.symbol(for: dsBalance?.currency ?? "CNY")
            symbol = .label(unit)
            if let base = dsScaleMax, base > 0, let amount = Double(value) { percent = 100 * amount / base }
        case .kimi, .openrouter, .siliconflow, .openai:
            if value.hasPrefix("$") || value.hasPrefix("¥") {
                unit = String(value.removeFirst())
                symbol = .label(unit)
            } else {
                symbol = provider == .kimi ? .label("¥") : .diamond
            }
        case .workbuddy, .qoder: symbol = .points
        case .volcengine:
            symbol = .token
            if let summary = volcSummary, summary.totalQuota > 0 {
                percent = summary.totalRemaining / summary.totalQuota * 100
            }
        case .claude: symbol = .token
        case .zhipu: symbol = percent == nil ? .diamond : .token
        default: symbol = .diamond
        }
        let text = currentSummaryRows.first.map { $0.0 + " " + $0.1 } ?? (unit + value)
        return QuotaRing(content: .single(value,percent), symbol: symbol, description: text, stale: isDataStale || showingCachedReading)
    }
}

final class StatusItemTitleView: NSView {
    private var ring: QuotaRing?
    var contentWidth: CGFloat { ring?.contentWidth ?? 0 }

    func update(_ ring: QuotaRing) {
        self.ring = ring
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ring else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
        ring.draw(in: bounds, dark: dark)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A shared ten-band sRGB scale for each period and for single balances with a known limit.
struct QuotaPalette {
    let dark: Bool
    var ink: NSColor { NSColor(white: dark ? 0.98 : 0.08, alpha: 1) }

    private static let bands: [(light: Int, dark: Int)] = [
        (0xB65352, 0xF39594), //   0–10  soft red
        (0xB8613C, 0xF7A17B), //  11–20  coral
        (0xB4712D, 0xF8B468), //  21–30  orange
        (0xAD8020, 0xF5C755), //  31–40  amber
        (0x9B871C, 0xF3DE69), //  41–50  gold
        (0x838D29, 0xD9E674), //  51–60  yellow-green
        (0x65903B, 0xB2E77D), //  61–70  lime
        (0x428B48, 0x89E38E), //  71–80  green
        (0x258457, 0x70DC9D), //  81–90  jade
        (0x157E67, 0x66D6B3)  // 91–100  emerald
    ]

    static func band(_ percent: Double) -> Int {
        // Match the rounded menu reading. In particular, a displayed 10 is still red.
        let displayed = Int(min(100, max(0, percent)).rounded(.toNearestOrEven))
        return max(0, displayed - 1) / 10
    }

    func tint(_ percent: Double) -> NSColor {
        let pair = Self.bands[Self.band(percent)]
        let rgb = dark ? pair.dark : pair.light
        return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                       blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }

    func dual(_ first: Double, _ second: Double) -> (upper: NSColor, lower: NSColor, diamond: NSColor) {
        let upper = tint(first), lower = tint(second)
        // Blend the two arc colours first. Scale every channel equally to lift
        // brightness without changing the hue or the relative contribution.
        func blend(_ a: CGFloat, _ b: CGFloat) -> CGFloat { 0.7 * a + 0.3 * b }
        let red = blend(upper.redComponent, lower.redComponent)
        let green = blend(upper.greenComponent, lower.greenComponent)
        let blue = blend(upper.blueComponent, lower.blueComponent)
        let peak = max(red, green, blue)
        let target: CGFloat = dark ? 0.99 : 0.80
        let gain = target / max(peak, 0.001)
        let diamond = NSColor(srgbRed: red * gain, green: green * gain, blue: blue * gain, alpha: 1)
        return (upper, lower, diamond)
    }
}

extension QuotaRing {
    // Coordinates are in points, with the origin at the ring centre and y pointing up.
    func draw(in bounds: NSRect, dark: Bool) {
        guard let ctx = NSGraphicsContext.current?.cgContext, bounds.width > 0, bounds.height > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let palette = QuotaPalette(dark: dark)
        let ink = palette.ink
        let track = ink.withAlphaComponent(0.22)
        let amber = palette.tint(25)
        let muted = ink.withAlphaComponent(0.73)
        let width = contentWidth
        let scale = min(1, bounds.height / 22, bounds.width / (width + 2))
        ctx.translateBy(x: bounds.midX, y: bounds.midY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        func text(_ str: String, x: CGFloat, y: CGFloat, font: NSFont, tint: NSColor) {
            let attrs: [NSAttributedString.Key:Any] = [.font: font, .foregroundColor: tint]
            let size = (str as NSString).size(withAttributes: attrs)
            let baseline = y - font.capHeight / 2
            (str as NSString).draw(at: NSPoint(x: x - size.width / 2, y: baseline - (size.height - font.ascender)),
                                   withAttributes: attrs)
        }
        func stroke(_ path: CGPath, _ tint: NSColor, _ thickness: CGFloat = 1.25) {
            ctx.setStrokeColor(tint.cgColor)
            ctx.setLineWidth(thickness)
            ctx.addPath(path)
            ctx.strokePath()
        }
        func line(_ pts: [(CGFloat,CGFloat)], _ tint: NSColor, _ thickness: CGFloat = 1.25) {
            let path = CGMutablePath()
            path.addLines(between: pts.map { CGPoint(x: $0.0, y: $0.1) })
            stroke(path,tint,thickness)
        }
        func arc(_ start: CGFloat, _ length: CGFloat, _ tint: NSColor, radius: CGFloat = 9.9) {
            guard length > 0 else { return }
            let path = CGMutablePath()
            path.addArc(center: .zero, radius: radius, startAngle: start * .pi/180,
                        endAngle: (start-length) * .pi/180, clockwise: true)
            stroke(path,tint,1.65)
        }
        func circle(_ radius: CGFloat, _ tint: NSColor) {
            stroke(CGPath(ellipseIn: CGRect(x: -radius, y: -radius, width: radius*2, height: radius*2),
                          transform: nil),tint)
        }
        func logo(_ tint: NSColor) {
            if stale {
                circle(4.1,muted)
                line([(0,2.4),(0,0),(1.9,-1.2)],muted)
                return
            }
            switch symbol {
            case .diamond:
                ctx.saveGState()
                ctx.rotate(by: .pi / 4)
                ctx.setFillColor(tint.cgColor)
                ctx.addPath(CGPath(roundedRect: CGRect(x:-3.25,y:-3.25,width:6.5,height:6.5),
                                   cornerWidth:1.25,cornerHeight:1.25,transform:nil))
                ctx.fillPath()
                ctx.restoreGState()
            case .label(let value):
                // Use actual glyph outlines, including fallback fonts for Chinese labels.
                let font = NSFont.systemFont(ofSize:value.count > 1 ? 8.2 : 11,weight:.bold)
                let line = CTLineCreateWithAttributedString(NSAttributedString(string:value,
                    attributes:[.font:font,.foregroundColor:tint]))
                let bounds = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
                ctx.saveGState()
                ctx.textMatrix = .identity
                let fit = min(1,13 / max(1,bounds.width))
                ctx.scaleBy(x:fit,y:fit)
                ctx.textPosition = CGPoint(x:-bounds.midX - 0.8,y:-bounds.midY)
                CTLineDraw(line,ctx)
                ctx.restoreGState()
            case .token:
                line([(0,5),(4.3,2.5),(4.3,-2.5),(0,-5),(-4.3,-2.5),(-4.3,2.5),(0,5)],tint)
                line([(-4.3,2.5),(0,0),(4.3,2.5)],tint,1)
                line([(0,0),(0,-5)],tint,1)
            case .points:
                line([(0,5),(1.6,1.6),(5,1.4),(2.4,-1),(3,-4.4),(0,-2.7),(-3,-4.4),(-2.4,-1),(-5,1.4),(-1.6,1.6),(0,5)],tint)
            }
        }

        switch content {
        case let .dual(a,b):
            let values = readings
            let upperFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
            let lowerFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
            if numbersOnly {
                text(values[0],x:0,y:5.3,font:upperFont,tint:ink)
                text(values[1],x:0,y:-5.3,font:lowerFont,tint:ink)
                return
            }
            let left: CGFloat = values[0].count == 3 ? 25 : 18
            ctx.translateBy(x:left-width/2,y:0)
            let colors = palette.dual(a, b)
            // Keep the arc centres at 56° and -124°.
            let arcs: [(CGFloat, CGFloat, Double, NSColor)] = [
                (107, 102, a, colors.upper), (-67, 114, b, colors.lower)
            ]
            for (start,span,pct,tint) in arcs {
                arc(start,span,stale ? track : tint.withAlphaComponent(0.32))
                arc(start,span * min(1,max(0,pct/100)),stale ? muted : tint)
            }
            text(values[0],x:-(left+4)/2,y:5.6,font:upperFont,tint:ink)
            text(values[1],x:(width-left+4)/2,y:-5.6,font:lowerFont,tint:ink)
            logo(colors.diamond)
        case let .single(_,percent):
            ctx.translateBy(x:10.5-width/2,y:0)
            let tint = percent.map(palette.tint) ?? muted
            arc(-42,276,stale || percent == nil ? track : tint.withAlphaComponent(0.32))
            if let percent { arc(-42,276 * min(1,max(0,percent/100)),stale ? muted : tint) }
            logo(tint)
            text(readings[0],x:width/2-0.5,y:0,font:Self.singleFont,tint:ink)
        case .failed:
            arc(109,106,track)
            arc(-71,106,track)
            circle(4.4,amber)
            line([(-1.5,-1.5),(1.5,1.5)],amber)
            line([(-1.5,1.5),(1.5,-1.5)],amber)
        case .loading:
            arc(109,106,muted)
            arc(-71,106,track)
            for x in [-3,0,3] { line([(CGFloat(x),0),(CGFloat(x),0.1)],muted,1.6) }
        }
    }
}
