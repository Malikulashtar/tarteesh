import SwiftUI
import AppKit
import TarteeshCore

/// Charcoal workspace, one gold accent. Blue is kept for path geometry, as in other vector tools.
enum Theme {
    static let canvas = NSColor(srgbRed: 0.075, green: 0.078, blue: 0.086, alpha: 1)
    static let panel = NSColor(srgbRed: 0.125, green: 0.129, blue: 0.141, alpha: 1)
    static let raised = NSColor(srgbRed: 0.176, green: 0.180, blue: 0.196, alpha: 1)
    static let line = NSColor(srgbRed: 0.235, green: 0.239, blue: 0.258, alpha: 1)
    static let gold = NSColor(srgbRed: 0.835, green: 0.678, blue: 0.396, alpha: 1)
    static let text = NSColor(srgbRed: 0.925, green: 0.910, blue: 0.875, alpha: 1)
    static let dim = NSColor(srgbRed: 0.640, green: 0.632, blue: 0.612, alpha: 1)
    static let path = NSColor(srgbRed: 0.180, green: 0.520, blue: 1.000, alpha: 1)
    static let extremum = NSColor(srgbRed: 0.102, green: 0.635, blue: 0.318, alpha: 1)
    static let between = NSColor(srgbRed: 0.949, green: 0.463, blue: 0.051, alpha: 1)
    static let removed = NSColor(srgbRed: 0.940, green: 0.330, blue: 0.290, alpha: 1)
}

extension Color {
    static let tCanvas = Color(nsColor: Theme.canvas)
    static let tPanel = Color(nsColor: Theme.panel)
    static let tRaised = Color(nsColor: Theme.raised)
    static let tLine = Color(nsColor: Theme.line)
    static let tGold = Color(nsColor: Theme.gold)
    static let tText = Color(nsColor: Theme.text)
    static let tDim = Color(nsColor: Theme.dim)
}

extension RGBA {
    var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    var color: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: a) }
    init(_ c: Color) {
        let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
        self.init(Double(n.redComponent), Double(n.greenComponent), Double(n.blueComponent), Double(n.alphaComponent))
    }
}

extension Vec2 {
    var cg: CGPoint { CGPoint(x: x, y: y) }
    init(_ p: CGPoint) { self.init(Double(p.x), Double(p.y)) }
}

extension Box {
    var cg: CGRect { isEmpty ? .zero : CGRect(x: minX, y: minY, width: width, height: height) }
}

extension BezierPath {
    func add(to p: CGMutablePath) {
        guard let f = nodes.first else { return }
        p.move(to: f.point.cg)
        for i in 0..<nodes.count {
            if isLine(i) { p.addLine(to: nodes[(i + 1) % nodes.count].point.cg) } else {
                let s = segment(i)
                p.addCurve(to: s.p3.cg, control1: s.c1.cg, control2: s.c2.cg)
            }
        }
        p.closeSubpath()
    }
}

extension Element {
    var cgPath: CGPath {
        let p = CGMutablePath()
        for q in paths { q.add(to: p) }
        return p
    }
}

func points(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
func grouped(_ v: Int) -> String { v.formatted(.number.grouping(.automatic)) }
