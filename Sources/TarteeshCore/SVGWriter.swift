import Foundation

public struct SVGOptions: Codable, Hashable, Sendable {
    /// One path per letterform or mark. Off joins everything into a single compound path.
    public var separateElements = true
    public var includeBackground = false
    /// Trim the page to the artwork.
    public var cropToArtwork = false
    public var precision = 2
    public init() {}
}

public enum SVGWriter {
    public static func number(_ v: Double, _ precision: Int) -> String {
        let k = pow(10, Double(precision))
        let r = (v * k).rounded() / k
        if r == 0 { return "0" }
        if r == r.rounded() { return String(Int(r)) }
        var s = String(format: "%.\(precision)f", locale: Locale(identifier: "en_US_POSIX"), r)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }

    public static func pathData(_ path: BezierPath, origin: Vec2 = .zero, precision: Int = 2) -> String {
        guard let first = path.nodes.first else { return "" }
        func f(_ p: Vec2) -> String { number(p.x - origin.x, precision) + " " + number(p.y - origin.y, precision) }
        var s = "M" + f(first.point)
        for i in 0..<path.nodes.count {
            let last = i == path.nodes.count - 1
            if path.isLine(i) {
                if !last { s += "L" + f(path.nodes[i + 1].point) }
            } else {
                let c = path.segment(i)
                s += "C" + f(c.c1) + " " + f(c.c2) + " " + f(c.p3)
            }
        }
        return s + "Z"
    }

    public static func svg(_ art: Artwork, options: SVGOptions = SVGOptions(), title: String = "Tarteesh") -> String {
        var frame = Box(minX: 0, minY: 0, maxX: art.width, maxY: art.height)
        if options.cropToArtwork {
            var b = Box.empty
            for e in art.elements { b.add(e.bounds) }
            if !b.isEmpty { frame = Box(minX: b.minX.rounded(.down), minY: b.minY.rounded(.down), maxX: b.maxX.rounded(.up), maxY: b.maxY.rounded(.up)) }
        }
        let o = Vec2(frame.minX, frame.minY)
        let w = frame.width, h = frame.height
        // Real-world size, so the artwork opens at the size it was written.
        let mmW = number(w / art.dpi * 25.4, 3), mmH = number(h / art.dpi * 25.4, 3)
        var s = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
        s += "<svg xmlns=\"http://www.w3.org/2000/svg\" version=\"1.1\" width=\"\(mmW)mm\" height=\"\(mmH)mm\" viewBox=\"0 0 \(number(w, 2)) \(number(h, 2))\">\n"
        s += "  <title>\(escape(title))</title>\n"
        if options.includeBackground, let b = art.background {
            s += "  <rect id=\"Background\" width=\"\(number(w, 2))\" height=\"\(number(h, 2))\" fill=\"\(b.hex)\"\(opacity(b))/>\n"
        }
        s += "  <g id=\"Calligraphy\" fill-rule=\"evenodd\">\n"
        if options.separateElements {
            var count: [ElementKind: Int] = [:]
            for e in art.elements {
                let n = (count[e.kind] ?? 0) + 1
                count[e.kind] = n
                let d = e.paths.map { pathData($0, origin: o, precision: options.precision) }.joined()
                s += "    <path id=\"\(e.kind.rawValue)-\(n)\" fill=\"\(e.fill.hex)\"\(opacity(e.fill)) d=\"\(d)\"/>\n"
            }
        } else {
            var groups: [(RGBA, [String])] = []
            for e in art.elements {
                let d = e.paths.map { pathData($0, origin: o, precision: options.precision) }.joined()
                if let i = groups.firstIndex(where: { $0.0 == e.fill }) { groups[i].1.append(d) } else { groups.append((e.fill, [d])) }
            }
            for (fill, d) in groups { s += "    <path fill=\"\(fill.hex)\"\(opacity(fill)) d=\"\(d.joined())\"/>\n" }
        }
        return s + "  </g>\n</svg>\n"
    }

    private static func opacity(_ c: RGBA) -> String { c.a < 0.999 ? " fill-opacity=\"\(number(c.a, 3))\"" : "" }
    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
