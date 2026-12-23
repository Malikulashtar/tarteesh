import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// Paths read from an SVG file, so an existing trace with too many anchors can be refined.
public struct ImportedPaths: Sendable {
    public var width: Double
    public var height: Double
    public var paths: [BezierPath]
    public var anchorCount: Int { paths.reduce(0) { $0 + $1.nodes.count } }
}

public enum SVGReader {
    public static func read(_ data: Data) throws -> ImportedPaths {
        let d = Delegate()
        let p = XMLParser(data: data)
        p.delegate = d
        guard p.parse() || !d.paths.isEmpty else { throw TarteeshError.unreadable("This SVG could not be read.") }
        guard !d.paths.isEmpty else { throw TarteeshError.unreadable("This SVG contains no closed paths to refine.") }
        var box = d.box ?? .empty
        if box.isEmpty || box.width < 1e-6 { for p in d.paths { box.add(p.bounds) } }
        let o = Vec2(box.minX, box.minY)
        let moved = d.paths.map { p in BezierPath(nodes: p.nodes.map { Node(point: $0.point - o, handleIn: $0.handleIn - o, handleOut: $0.handleOut - o, kind: $0.kind) }) }
        return ImportedPaths(width: box.width, height: box.height, paths: moved)
    }

    struct Affine {
        var a = 1.0, b = 0.0, c = 0.0, d = 1.0, e = 0.0, f = 0.0
        func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x + c * p.y + e, b * p.x + d * p.y + f) }
        func then(_ m: Affine) -> Affine { // self ∘ m: m applies first
            Affine(a: a * m.a + c * m.b, b: b * m.a + d * m.b, c: a * m.c + c * m.d, d: b * m.c + d * m.d,
                   e: a * m.e + c * m.f + e, f: b * m.e + d * m.f + f)
        }
    }

    static func numbers(_ s: String) -> [Double] {
        var out: [Double] = []
        var cur = "", dot = false, exp = false
        func flush() { if let v = Double(cur) { out.append(v) }; cur = ""; dot = false; exp = false }
        for ch in s {
            switch ch {
            case "0"..."9": cur.append(ch)
            case ".": if dot || exp { flush() }; cur.append(ch); dot = true
            case "-", "+": if let l = cur.last, l != "e", l != "E" { flush() }; cur.append(ch)
            case "e", "E": if !cur.isEmpty { cur.append(ch); exp = true }
            default: if !cur.isEmpty { flush() }
            }
        }
        if !cur.isEmpty { flush() }
        return out
    }

    static func transform(_ s: String) -> Affine {
        var m = Affine()
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t\r"))
            let v = numbers(String(rest[rest.index(after: open)..<close]))
            switch name {
            case "matrix" where v.count == 6: m = m.then(Affine(a: v[0], b: v[1], c: v[2], d: v[3], e: v[4], f: v[5]))
            case "translate" where !v.isEmpty: m = m.then(Affine(e: v[0], f: v.count > 1 ? v[1] : 0))
            case "scale" where !v.isEmpty: m = m.then(Affine(a: v[0], d: v.count > 1 ? v[1] : v[0]))
            case "rotate" where !v.isEmpty:
                let r = v[0] * .pi / 180, R = Affine(a: cos(r), b: sin(r), c: -sin(r), d: cos(r))
                if v.count == 3 { m = m.then(Affine(e: v[1], f: v[2])).then(R).then(Affine(e: -v[1], f: -v[2])) } else { m = m.then(R) }
            case "skewX" where v.count == 1: m = m.then(Affine(c: tan(v[0] * .pi / 180)))
            case "skewY" where v.count == 1: m = m.then(Affine(b: tan(v[0] * .pi / 180)))
            default: break
            }
            rest = rest[rest.index(after: close)...]
        }
        return m
    }

    /// Parses path data into closed subpaths.
    static func parse(_ d: String, _ m: Affine) -> [BezierPath] {
        var out: [BezierPath] = []
        var nodes: [Node] = []
        var cur = Vec2.zero, start = Vec2.zero
        var lastC = Vec2.zero, lastQ = Vec2.zero, prev: Character = " "
        func begin(_ p: Vec2) { nodes = [Node(point: p, handleIn: p, handleOut: p, kind: .corner)] }
        func line(_ p: Vec2) { nodes.append(Node(point: p, handleIn: p, handleOut: p, kind: .corner)); cur = p }
        func curve(_ a: Vec2, _ b: Vec2, _ p: Vec2) {
            if nodes.isEmpty { begin(cur) }
            nodes[nodes.count - 1].handleOut = a
            nodes.append(Node(point: p, handleIn: b, handleOut: p, kind: .corner)); cur = p
        }
        func close() {
            if nodes.count > 1, let l = nodes.last, l.point.distance(to: nodes[0].point) < 1e-6 { nodes[0].handleIn = l.handleIn; nodes.removeLast() }
            if nodes.count > 1 {
                out.append(BezierPath(nodes: nodes.map { Node(point: m.apply($0.point), handleIn: m.apply($0.handleIn), handleOut: m.apply($0.handleOut), kind: .corner) }))
            }
            nodes = []
        }
        var tokens: [(Character, String)] = []
        for ch in d {
            if ch.isLetter && ch != "e" && ch != "E" { tokens.append((ch, "")) } else if !tokens.isEmpty { tokens[tokens.count - 1].1.append(ch) }
        }
        for (cmd, body) in tokens {
            let rel = cmd.isLowercase
            let C = Character(cmd.uppercased())
            let v = C == "A" ? arcNumbers(body) : numbers(body)
            var i = 0
            func pt(_ k: Int) -> Vec2 { let p = Vec2(v[k], v[k + 1]); return rel ? cur + p : p }
            switch C {
            case "M":
                while i + 1 < v.count {
                    let p = pt(i)
                    if i == 0 { if !nodes.isEmpty { close() }; cur = p; start = p; begin(p) } else { line(p) }
                    i += 2
                }
            case "L": while i + 1 < v.count { if nodes.isEmpty { begin(cur) }; line(pt(i)); i += 2 }
            case "H": while i < v.count { if nodes.isEmpty { begin(cur) }; line(Vec2(rel ? cur.x + v[i] : v[i], cur.y)); i += 1 }
            case "V": while i < v.count { if nodes.isEmpty { begin(cur) }; line(Vec2(cur.x, rel ? cur.y + v[i] : v[i])); i += 1 }
            case "C": while i + 5 < v.count { let a = pt(i), b = pt(i + 2), p = pt(i + 4); lastC = b; curve(a, b, p); i += 6 }
            case "S":
                while i + 3 < v.count {
                    let a = (prev == "C" || prev == "S" || i > 0) ? cur * 2 - lastC : cur
                    let b = pt(i), p = pt(i + 2); lastC = b; curve(a, b, p); i += 4
                }
            case "Q", "T":
                let step = C == "Q" ? 4 : 2
                while i + step - 1 < v.count {
                    let q = C == "Q" ? pt(i) : ((prev == "Q" || prev == "T" || i > 0) ? cur * 2 - lastQ : cur)
                    let p = pt(i + step - 2), s = cur
                    lastQ = q
                    curve(s + (q - s) * (2.0 / 3), p + (q - p) * (2.0 / 3), p); i += step
                }
            case "A":
                while i + 6 < v.count {
                    let p = pt(i + 5)
                    for c in arc(cur, v[i], v[i + 1], v[i + 2], v[i + 3] != 0, v[i + 4] != 0, p) { curve(c.c1, c.c2, c.p3) }
                    cur = p; i += 7
                }
            case "Z": close(); cur = start
            default: break
            }
            prev = C
        }
        if !nodes.isEmpty { close() }
        return out
    }

    /// Arc flags may be written without separators, as in "0 01".
    private static func arcNumbers(_ s: String) -> [Double] {
        var out: [Double] = []
        var i = s.startIndex
        func skip() { while i < s.endIndex, s[i] == " " || s[i] == "," || s[i].isWhitespace { i = s.index(after: i) } }
        while true {
            skip()
            if i >= s.endIndex { break }
            let k = out.count % 7
            if k == 3 || k == 4 { out.append(s[i] == "1" ? 1 : 0); i = s.index(after: i); continue }
            var t = "", dot = false
            while i < s.endIndex {
                let ch = s[i]
                if ch.isNumber { t.append(ch) } else if ch == ".", !dot { dot = true; t.append(ch) } else if (ch == "-" || ch == "+") && (t.isEmpty || t.last == "e") { t.append(ch) } else if ch == "e" || ch == "E" { t.append("e") } else { break }
                i = s.index(after: i)
            }
            guard let v = Double(t) else { break }
            out.append(v)
        }
        return out
    }

    private static func arc(_ p0: Vec2, _ rx0: Double, _ ry0: Double, _ rot: Double, _ large: Bool, _ sweep: Bool, _ p1: Vec2) -> [Cubic] {
        var rx = abs(rx0), ry = abs(ry0)
        if rx < 1e-9 || ry < 1e-9 || p0.distance(to: p1) < 1e-9 { return [Cubic(p0, p0, p1, p1)] }
        let phi = rot * .pi / 180
        let d = ((p0 - p1) * 0.5).rotated(by: -phi)
        let l = d.x * d.x / (rx * rx) + d.y * d.y / (ry * ry)
        if l > 1 { rx *= l.squareRoot(); ry *= l.squareRoot() }
        let num = max(0, rx * rx * ry * ry - rx * rx * d.y * d.y - ry * ry * d.x * d.x)
        let k = (large == sweep ? -1.0 : 1.0) * (num / (rx * rx * d.y * d.y + ry * ry * d.x * d.x)).squareRoot()
        let cp = Vec2(k * rx * d.y / ry, -k * ry * d.x / rx)
        let c = cp.rotated(by: phi) + (p0 + p1) * 0.5
        let u = Vec2((d.x - cp.x) / rx, (d.y - cp.y) / ry), v = Vec2((-d.x - cp.x) / rx, (-d.y - cp.y) / ry)
        let a0 = atan2(u.y, u.x)
        var da = turnAngle(u, v)
        if sweep && da < 0 { da += 2 * .pi }
        if !sweep && da > 0 { da -= 2 * .pi }
        let n = max(1, Int((abs(da) / (.pi / 2)).rounded(.up)))
        let s = da / Double(n), h = 4.0 / 3 * tan(s / 4)
        func e(_ a: Double) -> Vec2 { Vec2(rx * cos(a), ry * sin(a)).rotated(by: phi) + c }
        func t(_ a: Double) -> Vec2 { Vec2(-rx * sin(a), ry * cos(a)).rotated(by: phi) }
        return (0..<n).map { i in
            let a = a0 + Double(i) * s, b = a + s
            return Cubic(e(a), e(a) + t(a) * h, e(b) - t(b) * h, e(b))
        }
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var stack = [Affine()], paths: [BezierPath] = [], box: Box?
        /// Depth inside elements that only define things for later use.
        var hidden = 0

        func parser(_ parser: XMLParser, didStartElement raw: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            let name = raw.split(separator: ":").last.map(String.init) ?? raw
            if hidden > 0 || ["defs", "clipPath", "mask", "symbol", "pattern", "marker"].contains(name) { hidden += 1; stack.append(stack.last!); return }
            let m = stack.last!.then(SVGReader.transform(a["transform"] ?? ""))
            stack.append(m)
            func n(_ k: String) -> Double { SVGReader.numbers(a[k] ?? "").first ?? 0 }
            let style = (a["style"] ?? "").replacingOccurrences(of: " ", with: "")
            let unfilled = a["fill"] == "none" || style.contains("fill:none") || a["display"] == "none" || style.contains("display:none")
            switch name {
            case "svg" where box == nil:
                let v = SVGReader.numbers(a["viewBox"] ?? "")
                if v.count == 4 { box = Box(minX: v[0], minY: v[1], maxX: v[0] + v[2], maxY: v[1] + v[3]) }
                else if n("width") > 0, n("height") > 0, a["width"]?.hasSuffix("%") != true { box = Box(minX: 0, minY: 0, maxX: n("width"), maxY: n("height")) }
            case "path" where !unfilled: paths += SVGReader.parse(a["d"] ?? "", m)
            case "polygon" where !unfilled, "polyline" where !unfilled:
                let v = SVGReader.numbers(a["points"] ?? "")
                if v.count >= 6 { paths += SVGReader.parse("M" + v.map { String($0) }.joined(separator: " ") + "Z", m) }
            case "rect" where !unfilled:
                let x = n("x"), y = n("y"), w = n("width"), h = n("height")
                // A plain rectangle covering the page is a background, not calligraphy.
                if let b = box, w >= b.width * 0.98, h >= b.height * 0.98 { break }
                if w > 0, h > 0 { paths += SVGReader.parse("M\(x) \(y)H\(x + w)V\(y + h)H\(x)Z", m) }
            case "circle" where !unfilled, "ellipse" where !unfilled:
                let cx = n("cx"), cy = n("cy"), rx = name == "circle" ? n("r") : n("rx"), ry = name == "circle" ? n("r") : n("ry")
                if rx > 0, ry > 0 { paths += SVGReader.parse("M\(cx - rx) \(cy)A\(rx) \(ry) 0 1 1 \(cx + rx) \(cy)A\(rx) \(ry) 0 1 1 \(cx - rx) \(cy)Z", m) }
            default: break
            }
        }
        func parser(_ parser: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) {
            if hidden > 0 { hidden -= 1 }
            if stack.count > 1 { stack.removeLast() }
        }
    }
}
