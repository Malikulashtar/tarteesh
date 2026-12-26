import Foundation

/// Rounds the ends of strokes and the points of dots a little, the way a cut nib leaves them.
///
/// Every outward corner gets one small curve that meets both of its sides smoothly. Where two strokes join, the
/// inward corner stays sharp, unless the ink itself is round there. How much is taken off follows the scan: a tip ends about where the ink ended, within
/// limits set by the stroke width and by how pointed the corner is.
extension CurveFitter {

    /// - Parameters:
    ///   - amount: 0 leaves every tip sharp, 1 is the usual light rounding.
    ///   - unit: stroke width the rounding is measured against.
    ///   - scan: the scanned edge, in samples that `nodeSample` refers to.
    ///   - keep: samples whose surroundings must stay as they are.
    ///   - extrema: puts an anchor on the outermost point of each tip.
    static func roundTips(_ f: inout Fitted, amount: Double, unit W: Double, scan: [Vec2], keep: (Int) -> Bool, extrema: Bool, least: Double) {
        let old = f.path, n = old.nodes.count, total = scan.count
        guard amount > 0.02, n > 1, total > 8 else { return }
        let curves: [Cubic] = (0..<n).map { i in
            if !old.isLine(i) { return old.segment(i) }
            let a = old.nodes[i].point, b = old.nodes[(i + 1) % n].point
            return Cubic(a, Vec2.lerp(a, b, 1.0 / 3), Vec2.lerp(a, b, 2.0 / 3), b)
        }
        let rulers = curves.map(Ruler.init)
        func prev(_ i: Int) -> Int { (i + n - 1) % n }
        func next(_ i: Int) -> Int { (i + 1) % n }
        func turn(_ i: Int) -> Double { turnAngle(curves[prev(i)].d1(1).lengthSquared > 1e-12 ? curves[prev(i)].d1(1) : curves[prev(i)].p3 - curves[prev(i)].c1, curves[i].d1(0).lengthSquared > 1e-12 ? curves[i].d1(0) : curves[i].c2 - curves[i].p0) }
        let isCorner = old.nodes.map { !$0.kind.isSmooth }
        /// Outward corners, seen from the ink. The tracer keeps the ink on the same side of outer edges and counters.
        let outward = (0..<n).map { isCorner[$0] && turn($0) > 0.2 && !keep(f.nodeSample[$0]) }
        /// How far the ink falls short of a corner.
        func short(_ q: Vec2, _ s: Int, _ reach: Int) -> Double {
            var d = Double.infinity
            for o in -min(reach, total / 3)...min(reach, total / 3) { d = min(d, scan[((s + o) % total + total) % total].distance(to: q)) }
            return d
        }
        let spacing = max(0.2, scan[0].distance(to: scan[1]))
        let hollow = (0..<n).map { isCorner[$0] && !outward[$0] && turn($0) < -0.5 && !keep(f.nodeSample[$0]) && short(old.nodes[$0].point, f.nodeSample[$0], Int(0.4 * W / spacing)) > max(2, 0.09 * W) }
        let isTip = (0..<n).map { outward[$0] || hollow[$0] }
        guard isTip.contains(true) else { return }

        // Two outward corners with a short cut between them are one end of a stroke.
        /// Distance to the next corner along the outline, and that corner.
        func ahead(_ i: Int) -> (Double, Int) {
            var s = i, d = 0.0
            for _ in 0..<n { d += rulers[s].length; s = next(s); if isCorner[s] { break } }
            return (d, s)
        }
        struct Tip { var first: Int; var last: Int; var before: Double; var after: Double; var sharpBefore: Bool; var sharpAfter: Bool }
        var tips: [Tip] = []
        let corners = (0..<n).filter { isCorner[$0] }, c = corners.count
        let gaps = corners.map { ahead($0).0 }
        var joined = [Bool](repeating: false, count: c)
        for a in 0..<c where c > 2 {
            let b = (a + 1) % c
            joined[a] = outward[corners[a]] && outward[corners[b]] && gaps[a] < 0.34 * W && turn(corners[a]) + turn(corners[b]) < 3.7
        }
        // Three in a row would swallow a whole small shape, so pairs are taken one at a time.
        var a = 0
        let from = (0..<c).first { !joined[($0 + c - 1) % c] } ?? 0
        while a < c {
            let i = (from + a) % c, pair = joined[i] && a + 1 < c
            if isTip[corners[i]] {
                let j = pair ? (i + 1) % c : i
                tips.append(Tip(first: corners[i], last: corners[j], before: gaps[(i + c - 1) % c], after: gaps[j],
                                sharpBefore: !isTip[corners[(i + c - 1) % c]], sharpAfter: !isTip[corners[(j + 1) % c]]))
            }
            a += pair ? 2 : 1
        }

        /// A place on the outline: segment and parameter.
        struct Place { var s: Int; var t: Double; var steps: Int }
        func back(_ i: Int, _ d: Double) -> Place {
            var s = prev(i), left = d, k = 0
            while left > rulers[s].length, k < n - 1, !isCorner[s] { left -= rulers[s].length; s = prev(s); k += 1 }
            return Place(s: s, t: rulers[s].parameter(max(0, rulers[s].length - left)), steps: k)
        }
        func forth(_ i: Int, _ d: Double) -> Place {
            var s = i, left = d, k = 0
            while left > rulers[s].length, k < n - 1, !isCorner[next(s)] { left -= rulers[s].length; s = next(s); k += 1 }
            return Place(s: s, t: rulers[s].parameter(min(left, rulers[s].length)), steps: k)
        }
        func at(_ p: Place) -> (Vec2, Vec2) { let v = curves[p.s].d1(p.t); return (curves[p.s].point(p.t), v.lengthSquared > 1e-12 ? v.normalized : (curves[p.s].p3 - curves[p.s].p0).normalized) }
        /// Distance along the edge from the start of a segment, as a sample.
        func sample(_ p: Place) -> Double {
            let s0 = Double(f.nodeSample[p.s]); var s1 = Double(f.nodeSample[next(p.s)])
            if s1 < s0 || (s1 == s0 && n == 1) { s1 += Double(total) }
            return s0 + (s1 - s0) * rulers[p.s].distance(p.t) / max(rulers[p.s].length, 1e-9)
        }

        struct Cap { var from: Place; var to: Place; var arc: Cubic }
        var caps: [Cap] = []
        for tip in tips {
            let roomA = tip.before * (tip.sharpBefore ? 0.6 : 0.42), roomB = tip.after * (tip.sharpAfter ? 0.6 : 0.42)
            var ta = min(roomA, 0.25 * W * min(amount, 1.6)), tb = min(roomB, 0.25 * W * min(amount, 1.6))
            guard min(ta, tb) > 0.2 else { continue }
            var best: Cap?
            if tip.first == tip.last {
                let i = tip.first, s = f.nodeSample[i]
                for _ in 0..<4 {
                    let A = back(i, ta), C = forth(i, tb), (p, u) = at(A), (q, v) = at(C)
                    let bend = abs(turnAngle(u, v)), den = u.cross(v)
                    var arc: Cubic, scale = 1.0
                    if bend > 0.15, bend < 3.0, abs(den) > 0.02 {
                        let x = (q - p).cross(v) / den, y = u.cross(q - p) / den
                        guard x > 0, y > 0 else { break }
                        let V = p + u * x, k = Self.table(bend, Self.fullness)
                        arc = Cubic(p, p + u * (k * x), q - v * (k * y), q)
                        let gap = short(V, s, max(3, Int((x + y) / spacing)))
                        let want = hollow[i] ? min(gap, 1.4 * Self.table(bend, Self.mostCut) * W)
                            : max(Self.table(bend, Self.leastCut), min(Self.table(bend, Self.mostCut), gap / W)) * W * amount
                        let have = arc.nearest(to: V).distance
                        scale = have > 1e-6 ? want / have : 1
                    } else {
                        // Sides that run almost parallel are closed off with a round end.
                        let h = 0.72 * p.distance(to: q)
                        arc = Cubic(p, p + u * h, q - v * h, q)
                    }
                    best = Cap(from: A, to: C, arc: arc)
                    let na = min(roomA, ta * max(0.5, min(2, scale))), nb = min(roomB, tb * max(0.5, min(2, scale)))
                    if abs(na - ta) + abs(nb - tb) < 0.02 * (ta + tb) { break }
                    ta = na; tb = nb
                }
            } else {
                // One curve over the whole end.
                let A = back(tip.first, ta), C = forth(tip.last, tb), (p, u) = at(A), (q, v) = at(C)
                let bend = turnAngle(u, v), den = u.cross(v), chord = p.distance(to: q)
                var h = (0.72 * chord, 0.72 * chord)
                if bend > 0.15, bend < 2.9, den > 0.05 {
                    let x = (q - p).cross(v) / den, y = u.cross(q - p) / den
                    if x > 0, y > 0 { h = (min(h.0, 0.68 * x), min(h.1, 0.68 * y)) }
                }
                best = Cap(from: A, to: C, arc: Cubic(p, p + u * h.0, q - v * h.1, q))
            }
            if let cap = best { caps.append(cap) }
        }
        guard !caps.isEmpty else { return }

        // Cut the outline at the caps and join it up again.
        struct Leg { var curve: Cubic; var start: Double; var kind: NodeKind?; var tip: Bool; var inserted: Bool? }
        var starts = [Double](repeating: 0, count: n), ends = [Double](repeating: 1, count: n), gone = [Bool](repeating: false, count: n)
        var capAfter: [Int: Int] = [:]
        for (k, cap) in caps.enumerated() {
            ends[cap.from.s] = cap.from.t; starts[cap.to.s] = cap.to.t; capAfter[cap.from.s] = k
            var s = next(cap.from.s)
            var guardrail = 0
            while s != cap.to.s, guardrail < n { gone[s] = true; s = next(s); guardrail += 1 }
        }
        var legs: [Leg] = []
        for s in 0..<n where !gone[s] {
            let t0 = starts[s], t1 = ends[s]
            var c = curves[s]
            if t1 < 1 { c = c.split(t1).0 }
            if t0 > 0 { c = c.split(min(0.999, t0 / max(t1, 1e-6))).1 }
            legs.append(Leg(curve: c, start: sample(Place(s: s, t: t0, steps: 0)), kind: t0 > 0 ? nil : old.nodes[s].kind, tip: t0 > 0, inserted: t0 > 0 ? nil : old.nodes[s].inserted))
            guard let k = capAfter[s] else { continue }
            let cap = caps[k]
            let s0 = sample(cap.from); var s1 = sample(cap.to)
            if s1 < s0 { s1 += Double(total) }
            var cuts = [0.0]
            if extrema {
                let len = Ruler(cap.arc)
                for t in (cap.arc.extremumParameters(horizontal: true) + cap.arc.extremumParameters(horizontal: false)).sorted() {
                    // One that lies a hair from the end of the cap is not worth an anchor.
                    if t - cuts.last! > 0.02, len.distance(t) > 0.12 * least, len.length - len.distance(t) > 0.12 * least { cuts.append(t) }
                }
            }
            cuts.append(1)
            var rest = cap.arc, from = 0.0
            for j in 1..<cuts.count {
                var piece = rest
                if cuts[j] < 1 { let x = rest.split((cuts[j] - from) / (1 - from)); piece = x.0; rest = x.1 }
                if j > 1 { Self.square(&legs[legs.count - 1].curve, &piece) }
                legs.append(Leg(curve: piece, start: s0 + (s1 - s0) * cuts[j - 1], kind: nil, tip: true, inserted: j > 1 ? true : nil))
                from = cuts[j]
            }
        }
        // Where a side already runs almost level or upright, it can go straight into the extremum of its tip. Likewise an
        // in-between anchor just before a tip has nothing left to do.
        do {
            let slack = max(0.3, 0.03 * W)
            var k = 0
            while k < legs.count, legs.count > 3 {
                let m = legs.count, b = (k + 1) % m, e = (k + 2) % m
                let v = legs[b].curve.c1 - legs[b].curve.p0, onAxis = min(abs(v.x), abs(v.y)) < 1e-6 * max(1, v.length)
                // Leg k runs into leg b, and the anchor between them only begins or ends a cap.
                let seam = extrema && legs[b].tip && legs[b].inserted != true && (legs[k].inserted == true || legs[e].inserted == true)
                let idle = !legs[b].tip && legs[b].kind?.isSmooth == true && !onAxis && (legs[e].tip && Ruler(legs[b].curve).length < 0.9 * W || legs[k].tip && Ruler(legs[k].curve).length < 0.9 * W)
                if seam || idle, let one = Self.merged(legs[k].curve, legs[b].curve, within: idle ? 2 * slack : slack) {
                    legs[k].curve = one; legs.remove(at: b)
                    if b < k { k -= 1 }
                    continue
                }
                k += 1
            }
        }
        var nodes: [Node] = [], samples: [Int] = []
        for i in legs.indices {
            let before = legs[(i + legs.count - 1) % legs.count].curve, l = legs[i]
            var node = Node(point: l.curve.p0, handleIn: before.c2, handleOut: l.curve.c1, kind: l.kind ?? .smooth)
            node.inserted = l.inserted; node.tip = l.tip ? true : nil
            nodes.append(node)
            samples.append(min(total - 1, Int(l.start) % total))
        }
        // Straight cuts that were not touched keep doing without handles.
        for i in nodes.indices {
            let j = (i + 1) % nodes.count
            if nodes[i].tip != true, nodes[j].tip != true, let s = (0..<n).first(where: { old.nodes[$0].point == nodes[i].point }), old.isLine(s) { nodes[i].handleOut = nodes[i].point; nodes[j].handleIn = nodes[j].point }
        }
        f = Fitted(path: BezierPath(nodes: nodes, isCounter: old.isCounter), nodeSample: samples)
    }

    /// Anchors that crowd together within a hair's breadth are one corner, and are made into one so that it can be rounded.
    static func gatherAnchors(_ f: inout Fitted, within reach: Double) {
        var i = 0
        while i < f.path.nodes.count, f.path.nodes.count > 3 {
            let n = f.path.nodes.count, j = (i + 1) % n, a = f.path.nodes[i], b = f.path.nodes[j]
            guard a.point.distance(to: b.point) < reach, Ruler(f.path.segment(i)).length < 1.6 * reach else { i += 1; continue }
            let u = f.path.tangentIn(i), v = f.path.tangentOut(j)
            let bend = abs(turnAngle(u, v))
            if bend < 0.35 { i += 1; continue }
            var q = Vec2.lerp(a.point, b.point, 0.5)
            let den = u.cross(v)
            if abs(den) > 0.3 {
                let x = a.point + u * ((b.point - a.point).cross(v) / den)
                if x.distance(to: q) < 1.5 * reach { q = x }
            }
            let start = a.hasHandleIn ? q + (a.handleIn - a.point) : q, end = b.hasHandleOut ? q + (b.handleOut - b.point) : q
            f.path.nodes[i] = Node(point: q, handleIn: start, handleOut: end, kind: bend > 1.75 ? .cusp : .corner)
            f.path.nodes.remove(at: j); f.nodeSample.remove(at: j)
            if j < i { i -= 1 }
        }
    }

    // Measured on finished lettering drawn by hand: turn of the corner in radians, and share of the stroke width.
    private static let leastCut: [(Double, Double)] = [(0.6, 0.012), (1.05, 0.032), (1.57, 0.052), (1.92, 0.060), (2.27, 0.090), (2.62, 0.17), (2.9, 0.30)]
    private static let mostCut: [(Double, Double)] = [(0.6, 0.025), (1.05, 0.060), (1.57, 0.090), (1.92, 0.110), (2.27, 0.180), (2.62, 0.34), (2.9, 0.70)]
    /// How far the handles of the cap reach towards the point.
    private static let fullness: [(Double, Double)] = [(1.0, 0.80), (1.57, 0.84), (1.92, 0.84), (2.27, 0.72), (2.62, 0.50), (2.9, 0.38)]
    private static func table(_ x: Double, _ t: [(Double, Double)]) -> Double {
        if x <= t[0].0 { return t[0].1 * (x / t[0].0) }
        for i in 1..<t.count where x <= t[i].0 { return t[i - 1].1 + (t[i].1 - t[i - 1].1) * (x - t[i - 1].0) / (t[i].0 - t[i - 1].0) }
        return t[t.count - 1].1
    }

    /// Clears the last digits, so that the handles at an extremum are exactly level or upright.
    private static func square(_ a: inout Cubic, _ b: inout Cubic) {
        let p = b.p0, v = b.c1 - a.c2
        if abs(v.x) < abs(v.y) { a.c2.x = p.x; b.c1.x = p.x } else { a.c2.y = p.y; b.c1.y = p.y }
        a.p3 = p
    }

    /// One curve in place of two, with the same ends and end directions, if it stays within `slack` of them.
    static func merged(_ a: Cubic, _ b: Cubic, within slack: Double) -> Cubic? {
        let u = (a.c1 - a.p0).normalized, v = (b.p3 - b.c2).normalized
        guard u.lengthSquared > 0.5, v.lengthSquared > 0.5, abs(turnAngle(u, v)) < 2.6 else { return nil }
        let ra = Ruler(a), rb = Ruler(b), whole = ra.length + rb.length
        guard whole > 1e-6 else { return nil }
        let goal = (1..<40).map { k -> Vec2 in
            let d = whole * Double(k) / 40
            return d < ra.length ? a.point(ra.parameter(d)) : b.point(rb.parameter(d - ra.length))
        } + (1..<8).map { b.point(Double($0) / 8) } + [b.p0]
        var x = max(0.1 * whole, a.p0.distance(to: a.c1)), y = b.p3.distance(to: b.c2) * 2
        func curve(_ x: Double, _ y: Double) -> Cubic { Cubic(a.p0, a.p0 + u * x, b.p3 - v * y, b.p3) }
        func miss(_ c: Cubic) -> (Double, Double) {
            let line = (0...40).map { c.point(Double($0) / 40) }
            var sum = 0.0, top = 0.0
            for g in goal { var d = Double.infinity; for k in 1..<line.count { d = min(d, Polygon.distance(g, line[k - 1], line[k])) }; sum += d * d; top = max(top, d) }
            return (sum, top)
        }
        var best = miss(curve(x, y)), sx = 0.3 * max(x, 0.05 * whole), sy = 0.3 * max(y, 0.05 * whole)
        for _ in 0..<60 where sx > 1e-3 * whole || sy > 1e-3 * whole {
            var moved = false
            for (dx, dy) in [(sx, 0.0), (-sx, 0.0), (0.0, sy), (0.0, -sy)] {
                let nx = x + dx, ny = y + dy
                guard nx > 0.1 * whole - 1e-9, ny > 0.004 * whole, nx < 0.95 * whole, ny < 0.95 * whole else { continue }
                let m = miss(curve(nx, ny))
                if m.0 < best.0 { best = m; x = nx; y = ny; moved = true }
            }
            if !moved { sx *= 0.5; sy *= 0.5 }
        }
        return best.1 <= slack ? curve(x, y) : nil
    }
}

/// Converts between distance along a segment and its parameter.
struct Ruler {
    private let marks: [Double]
    let length: Double
    init(_ c: Cubic) {
        var run = 0.0, last = c.p0, m = [0.0]
        for k in 1...40 { let q = c.point(Double(k) / 40); run += q.distance(to: last); last = q; m.append(run) }
        marks = m; length = run
    }
    func parameter(_ d: Double) -> Double {
        if d <= 0 { return 0 }
        for k in 1..<marks.count where marks[k] >= d { return (Double(k - 1) + (d - marks[k - 1]) / max(marks[k] - marks[k - 1], 1e-12)) / Double(marks.count - 1) }
        return 1
    }
    func distance(_ t: Double) -> Double {
        let x = max(0, min(1, t)) * Double(marks.count - 1), k = min(marks.count - 2, Int(x))
        return marks[k] + (marks[k + 1] - marks[k]) * (x - Double(k))
    }
}
