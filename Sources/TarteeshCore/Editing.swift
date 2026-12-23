import Foundation

// Node editing. Every operation keeps the rest of the path exactly where it is.

public extension BezierPath {
    /// Adds an anchor on a segment without changing the curve. Returns its index.
    @discardableResult
    mutating func insertNode(segment i: Int, t: Double) -> Int {
        let j = (i + 1) % nodes.count
        let line = isLine(i)
        let (a, b) = segment(i).split(t)
        if line {
            let p = Vec2.lerp(nodes[i].point, nodes[j].point, t)
            nodes.insert(Node(point: p, handleIn: p, handleOut: p, kind: .corner), at: i + 1)
            return i + 1
        }
        nodes[i].handleOut = a.c1
        nodes[j].handleIn = b.c2
        for k in [i, j] where nodes[k].kind == .symmetric { nodes[k].kind = .smooth }
        nodes.insert(Node(point: a.p3, handleIn: a.c2, handleOut: b.c1, kind: .smooth), at: i + 1)
        return i + 1
    }

    /// Removes an anchor and refits the joined segment to the curve that was there.
    mutating func removeNode(_ i: Int) {
        guard nodes.count > 2, nodes.indices.contains(i) else { return }
        let n = nodes.count
        let p = (i + n - 1) % n, q = (i + 1) % n
        let first = segment(p), second = segment(i)
        var pts: [Vec2] = []
        // Samples are shared out by length, so a short stretch does not outweigh the long one next to it.
        func reach(_ c: Cubic) -> Double { (0..<12).reduce(0) { $0 + c.point(Double($1) / 12).distance(to: c.point(Double($1 + 1) / 12)) } }
        let l0 = reach(first), l1 = reach(second)
        let m0 = max(1, min(47, Int((48 * l0 / max(l0 + l1, 1e-9)).rounded()))), m1 = 48 - m0
        for k in 0..<m0 { pts.append(first.point(Double(k) / Double(m0))) }
        for k in 0...m1 { pts.append(second.point(Double(k) / Double(m1))) }
        let bothLines = isLine(p) && isLine(i)
        let t0 = tangentOut(p), t1 = -tangentIn(q)
        if bothLines {
            nodes[p].handleOut = nodes[p].point; nodes[q].handleIn = nodes[q].point
        } else {
            var c = CurveFitter.fitFree(pts, t0, t1)
            // De Casteljau backwards: where the anchor merely divided one curve, this gives that curve back exactly.
            let li = nodes[i].handleIn.distance(to: nodes[i].point), lo = nodes[i].handleOut.distance(to: nodes[i].point)
            if nodes[i].kind.isSmooth, li > 1e-9, lo > 1e-9, n > 2 {
                let r = li / (li + lo)
                let whole = Cubic(first.p0, first.p0 + (first.c1 - first.p0) * (1 / r), second.p3 + (second.c2 - second.p3) * (1 / (1 - r)), second.p3)
                if whole.drift(from: [first, second]) < c.drift(from: [first, second]) + 0.005 { c = whole }
            }
            nodes[p].handleOut = c.c1; nodes[q].handleIn = c.c2
        }
        for k in [p, q] where nodes[k].kind == .symmetric { nodes[k].kind = .smooth }
        nodes.remove(at: i)
    }

    /// Direction in which the path leaves anchor i.
    func tangentOut(_ i: Int) -> Vec2 {
        let s = segment(i)
        for q in [s.c1, s.c2, s.p3] where q.distance(to: s.p0) > 1e-3 { return (q - s.p0).normalized }
        return Vec2(1, 0)
    }
    /// Direction in which the path arrives at anchor i.
    func tangentIn(_ i: Int) -> Vec2 {
        let s = segment((i + nodes.count - 1) % nodes.count)
        for q in [s.c2, s.c1, s.p0] where q.distance(to: s.p3) > 1e-3 { return (s.p3 - q).normalized }
        return Vec2(1, 0)
    }

    /// Changes how an anchor behaves and lines its handles up to match.
    mutating func convertNode(_ i: Int, to kind: NodeKind) {
        let n = nodes.count
        var node = nodes[i]
        defer { nodes[i] = node }
        node.kind = kind
        guard kind.isSmooth else { return }
        let prev = nodes[(i + n - 1) % n].point, next = nodes[(i + 1) % n].point
        var li = node.handleIn.distance(to: node.point), lo = node.handleOut.distance(to: node.point)
        if li < 1e-3 { li = prev.distance(to: node.point) / 3 }
        if lo < 1e-3 { lo = next.distance(to: node.point) / 3 }
        var dir = (tangentIn(i) + tangentOut(i)).normalized
        if dir == .zero { dir = (next - prev).normalized }
        if kind == .symmetric { let m = (li + lo) / 2; li = m; lo = m }
        node.handleIn = node.point - dir * li
        node.handleOut = node.point + dir * lo
    }

    /// Moves an anchor together with its handles.
    mutating func moveNode(_ i: Int, by d: Vec2) {
        nodes[i].point += d; nodes[i].handleIn += d; nodes[i].handleOut += d
    }

    /// Moves one handle. Smooth anchors keep their handles in line, symmetrical ones keep them equal.
    mutating func moveHandle(_ i: Int, outgoing: Bool, to p: Vec2, breakTangent: Bool = false) {
        var n = nodes[i]
        if outgoing { n.handleOut = p } else { n.handleIn = p }
        if breakTangent { if n.kind.isSmooth { n.kind = .corner } } else if n.kind.isSmooth {
            let d = (p - n.point).normalized
            if d != .zero {
                let other = outgoing ? n.handleIn.distance(to: n.point) : n.handleOut.distance(to: n.point)
                let l = n.kind == .symmetric ? p.distance(to: n.point) : other
                if outgoing { n.handleIn = n.point - d * l } else { n.handleOut = n.point - d * l }
            }
        }
        nodes[i] = n
    }

    /// Evens out a stretch of anchors: aligns tangents and sets handles to a third of each span.
    mutating func smoothNodes(_ set: Set<Int>) {
        let n = nodes.count
        guard n > 2 else { return }
        let old = self
        for i in set where nodes[i].kind.isSmooth {
            let a = old.nodes[(i + n - 1) % n].point, b = old.nodes[i].point, c = old.nodes[(i + 1) % n].point
            let la = max(1e-6, a.distance(to: b)), lc = max(1e-6, c.distance(to: b))
            // Tangent of the circle-like curve through three points, blended with the current one.
            let chord = ((b - a) * (lc / la) + (c - b) * (la / lc)).normalized
            let now = (old.tangentIn(i) + old.tangentOut(i)).normalized
            let d = (chord + now).normalized
            if d == .zero { continue }
            nodes[i].handleIn = b - d * ((old.nodes[i].handleIn.distance(to: b) + la / 3) / 2)
            nodes[i].handleOut = b + d * ((old.nodes[i].handleOut.distance(to: b) + lc / 3) / 2)
            nodes[i].kind = .smooth
        }
    }

    /// Closest spot on the path to a point.
    func nearest(to q: Vec2, within limit: Double = .infinity) -> (segment: Int, t: Double, distance: Double)? {
        var best: (Int, Double, Double)?
        for i in 0..<nodes.count {
            let s = segment(i)
            var b = Box.empty
            b.add(s.p0); b.add(s.c1); b.add(s.c2); b.add(s.p3)
            let cap = min(limit, best?.2 ?? .infinity)
            if cap.isFinite, !b.insetBy(-cap).contains(q) { continue }
            let r: (t: Double, distance: Double)
            if isLine(i) {
                let ab = s.p3 - s.p0
                let t = max(0, min(1, (q - s.p0).dot(ab) / max(1e-12, ab.lengthSquared)))
                r = (t, q.distance(to: s.p0 + ab * t))
            } else { r = s.nearest(to: q) }
            if r.distance <= cap { best = (i, r.t, r.distance) }
        }
        return best.map { (segment: $0.0, t: $0.1, distance: $0.2) }
    }
}

public extension Element {
    func contains(_ q: Vec2) -> Bool {
        guard bounds.contains(q) else { return false }
        var inside = false
        for p in paths where Polygon.contains(p.flattened(tolerance: 0.3), q) { inside.toggle() }
        return inside
    }
}

extension CurveFitter {
    /// Least-squares cubic through ordered points with fixed end directions.
    static func fitFree(_ pts: [Vec2], _ t0: Vec2, _ t1: Vec2) -> Cubic {
        let g = Guide(pts, closed: false, scale: 1).withEndTangents(t0, -t1)
        return fit(g, 0, pts.count - 1, samples: 40, passes: 8).0
    }
}

extension CurveFitter.Guide {
    func withEndTangents(_ a: Vec2, _ b: Vec2) -> CurveFitter.Guide {
        var t = tangent
        t[0] = a; t[t.count - 1] = b
        return CurveFitter.Guide(p: p, closed: closed, len: len, tangent: t, turned: turned, curvature: curvature)
    }
    init(p: [Vec2], closed: Bool, len: [Double], tangent: [Vec2], turned: [Double], curvature: [Double]) {
        self.p = p; self.closed = closed; self.len = len; self.tangent = tangent; self.turned = turned; self.curvature = curvature
    }
}

extension Cubic {
    /// The furthest this curve strays from a chain of curves with the same ends.
    func drift(from chain: [Cubic]) -> Double {
        let line = (0...96).map { point(Double($0) / 96) }
        var worst = 0.0, at = 0
        for c in chain {
            for k in 0...16 {
                let q = c.point(Double(k) / 16)
                // Both run the same way, so the closest place only moves forward.
                var best = Double.infinity, spot = at
                for j in at..<96 {
                    let a = line[j], d = line[j + 1] - a, l = d.dot(d)
                    let t = l > 0 ? max(0, min(1, (q - a).dot(d) / l)) : 0
                    let r = (a + d * t).distance(to: q)
                    if r < best { best = r; spot = j }
                }
                worst = max(worst, best)
                at = max(0, spot - 1)
            }
        }
        return worst
    }
}
