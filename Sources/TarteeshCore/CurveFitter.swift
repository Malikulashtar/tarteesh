import Foundation

/// Fits the fewest cubic Béziers that follow a refined edge, then balances the handles.
enum CurveFitter {

    /// One fitted segment between two samples of a run.
    struct Piece {
        var a: Int, b: Int
        var curve: Cubic
        var error: Double
    }

    /// A run of edge with its running length, tangents and curvature.
    struct Guide {
        let p: [Vec2]
        let closed: Bool
        let len: [Double]
        let tangent: [Vec2]
        /// Total absolute turn up to each sample.
        let turned: [Double]
        let curvature: [Double]

        /// For closed edges the first point must be repeated at the end.
        init(_ pts: [Vec2], closed: Bool, scale: Double) {
            p = pts; self.closed = closed
            let n = pts.count
            var l = [Double](repeating: 0, count: n)
            for i in 1..<n { l[i] = l[i - 1] + pts[i].distance(to: pts[i - 1]) }
            len = l
            let h = max(1e-6, l[n - 1] / Double(n - 1))
            func at(_ i: Int) -> Vec2 {
                if closed { let m = n - 1; return pts[((i % m) + m) % m] }
                return pts[max(0, min(n - 1, i))]
            }
            let g = max(1, Int((0.8 / h).rounded()))
            var t = [Vec2](repeating: .zero, count: n)
            for i in 0..<n {
                if closed || (i >= g && i < n - g) { t[i] = (at(i + g) - at(i - g)).normalized }
                else if i < g {
                    // One-sided second-order estimate, so end tangents at corners stay true.
                    let k = min(g, (n - 1) / 2)
                    if k >= 1 { t[i] = i == 0 ? (pts[k] * 4 - pts[2 * k] - pts[0] * 3).normalized : (at(i + k) - pts[0]).normalized }
                    else { t[i] = (pts[n - 1] - pts[0]).normalized }
                } else {
                    let k = min(g, (n - 1) / 2)
                    if k >= 1 { t[i] = i == n - 1 ? (pts[n - 1] * 3 + pts[n - 1 - 2 * k] - pts[n - 1 - k] * 4).normalized : (pts[n - 1] - at(i - k)).normalized }
                    else { t[i] = (pts[n - 1] - pts[0]).normalized }
                }
            }
            tangent = t
            var tt = [Double](repeating: 0, count: n)
            for i in 1..<n { tt[i] = tt[i - 1] + abs(turnAngle(t[i - 1], t[i])) }
            turned = tt
            let c = max(1, Int((max(1.2, scale * 0.1) / h).rounded()))
            var k = [Double](repeating: 0, count: n)
            for i in 0..<n {
                let a = closed ? i - c : max(0, i - c), b = closed ? i + c : min(n - 1, i + c)
                let m = n - 1
                let ta = closed ? t[((a % m) + m) % m] : t[a], tb = closed ? t[((b % m) + m) % m] : t[b]
                k[i] = turnAngle(ta, tb) / max(1e-6, Double(b - a) * h)
            }
            curvature = k
        }
    }

    // MARK: Fitting one piece

    static func fit(_ g: Guide, _ a: Int, _ b: Int, samples: Int = 22, passes: Int = 4) -> (Cubic, Double, Double) {
        let p0 = g.p[a], p3 = g.p[b]
        let t0 = g.tangent[a], t3 = -g.tangent[b]
        let L = g.len[b] - g.len[a]
        let n = b - a
        if n <= 1 || L < 1e-9 {
            let d = max(L, 1e-9) / 3
            return (Cubic(p0, p0 + t0 * d, p3 + t3 * d, p3), 0, 0)
        }
        let m = min(samples, n - 1)
        var q = [Vec2](), u = [Double]()
        q.reserveCapacity(m); u.reserveCapacity(m)
        for k in 1...m {
            let i = a + (k * n) / (m + 1)
            if i == a || i == b { continue }
            q.append(g.p[i]); u.append((g.len[i] - g.len[a]) / L)
        }
        var best = Cubic(p0, p0 + t0 * (L / 3), p3 + t3 * (L / 3), p3)
        var bestErr = Double.infinity, bestSq = Double.infinity
        for pass in 0..<passes {
            var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
            for (i, t) in u.enumerated() {
                let s = 1 - t
                let b0 = s * s * s, b1 = 3 * s * s * t, b2 = 3 * s * t * t, b3 = t * t * t
                let A = t0 * b1, B = t3 * b2
                let r = q[i] - p0 * (b0 + b1) - p3 * (b2 + b3)
                c00 += A.dot(A); c01 += A.dot(B); c11 += B.dot(B)
                x0 += A.dot(r); x1 += B.dot(r)
            }
            let det = c00 * c11 - c01 * c01
            var a0 = L / 3, a1 = L / 3
            if det > 1e-9 * c00 * c11 {
                a0 = (x0 * c11 - x1 * c01) / det
                a1 = (c00 * x1 - c01 * x0) / det
            }
            let lo = 0.06 * L, hi = 0.75 * L
            if !(a0 >= lo && a0 <= hi) || !(a1 >= lo && a1 <= hi) {
                // Hold the runaway handle and solve for the other.
                a0 = max(lo, min(hi, a0.isFinite ? a0 : L / 3))
                a1 = c11 > 1e-12 ? max(lo, min(hi, (x1 - c01 * a0) / c11)) : L / 3
                a0 = c00 > 1e-12 ? max(lo, min(hi, (x0 - c01 * a1) / c00)) : L / 3
            }
            let c = Cubic(p0, p0 + t0 * a0, p3 + t3 * a1, p3)
            var worst = 0.0, sq = 0.0
            for i in 0..<u.count {
                // Newton step towards the closest point on the curve.
                var t = u[i]
                let d = c.point(t) - q[i], v = c.d1(t), w = c.d2(t)
                let den = v.dot(v) + d.dot(w)
                if abs(den) > 1e-9 { t = max(0, min(1, t - d.dot(v) / den)) }
                u[i] = t
                let e = (c.point(t) - q[i]).lengthSquared
                worst = max(worst, e); sq += e
            }
            if worst < bestErr { bestErr = worst; bestSq = sq; best = c }
            if pass > 0 && worst > bestErr * 0.98 && pass > 1 { break }
        }
        return (best, bestErr.squareRoot(), (bestSq / Double(max(1, u.count))).squareRoot())
    }

    // MARK: Choosing anchors

    /// Shortest-path search over possible anchors: fewest pieces first, then the closest fit.
    static func pieces(_ g: Guide, tolerance: Double, scale: Double, required: [Int] = []) -> [Piece] {
        let n = g.p.count
        let total = g.len[n - 1]
        if n < 4 || total < 1.2 { let f = fit(g, 0, n - 1); return [Piece(a: 0, b: n - 1, curve: f.0, error: f.1)] }

        // Candidate anchors: evenly spread, nudged to structural points (inflections, bend peaks, extremes).
        let h = total / Double(n - 1)
        let spacing = max(2, Int((max(1.6, min(7, scale * 0.13)) / h).rounded()))
        var value = [Double](repeating: 0, count: n)
        if n > 6 {
            for i in 1..<(n - 1) {
                let k0 = g.curvature[i - 1], k1 = g.curvature[i], k2 = g.curvature[i + 1]
                if (k0 < 0) != (k2 < 0) { value[i] += 0.10 }                                           // inflection
                if abs(k1) >= abs(k0), abs(k1) > abs(k2), abs(k1) * scale > 0.5 { value[i] += 0.12 }     // peak of a bend
                let a = g.tangent[i - 1], b = g.tangent[i + 1]
                if a.x * b.x < 0 || a.y * b.y < 0 { value[i] += 0.12 }                                  // horizontal or vertical extreme
            }
        }
        var cand = [0]
        var i = spacing
        while i < n - 1 - spacing / 2 {
            var b = i
            for j in max(cand[cand.count - 1] + 1, i - spacing / 2)...min(n - 2, i + spacing / 2) where value[j] > value[b] { b = j }
            if b > cand[cand.count - 1] { cand.append(b) }
            i += spacing
        }
        cand.append(n - 1)
        // Extrema are fixed anchors: every solution passes through them, and the rest are chosen around them.
        let fixed = required.filter { $0 > 0 && $0 < n - 1 }
        if !fixed.isEmpty {
            let clear = max(1, spacing / 2)
            cand = cand.filter { c in c == 0 || c == n - 1 || !fixed.contains { abs($0 - c) < clear } }
            cand = Array(Set(cand + fixed)).sorted()
        }
        let isFixed = Set(fixed)

        let m = cand.count
        var cost = [Double](repeating: .infinity, count: m), from = [Int](repeating: 0, count: m)
        var curve = [Cubic?](repeating: nil, count: m), err = [Double](repeating: 0, count: m)
        cost[0] = 0
        let maxTurn = 1.95 // about 112°, the most a single cubic should carry
        for j in 1..<m {
            var misses = 0
            var k = j - 1
            while k >= 0 {
                let a = cand[k], b = cand[j]
                let turn = g.turned[b] - g.turned[a]
                if turn > maxTurn && k < j - 1 { break }
                let f = fit(g, a, b, samples: 18, passes: 3)
                if f.1 <= tolerance || k == j - 1 {
                    if f.1 <= tolerance { misses = 0 }
                    let r = f.2 / tolerance
                    let over = f.1 > tolerance ? 4.0 : 0
                    let c = cost[k] + 1 - (b < n - 1 ? value[b] : 0) + 0.8 * r * r + over
                    if c < cost[j] { cost[j] = c; from[j] = k; curve[j] = f.0; err[j] = f.1 }
                } else {
                    misses += 1
                    if misses >= 4 { break }
                }
                if isFixed.contains(a) { break }
                k -= 1
            }
        }
        var out: [Piece] = []
        var j = m - 1
        while j > 0 {
            out.append(Piece(a: cand[from[j]], b: cand[j], curve: curve[j]!, error: err[j]))
            j = from[j]
        }
        return out.reversed()
    }

    // MARK: Handle optimisation

    /// Adjusts handle lengths so curvature runs evenly through each smooth anchor,
    /// without letting the curve leave the refined edge.
    static func balance(_ piece: inout Piece, _ g: Guide, tolerance: Double, strength: Double) {
        guard strength > 0.01, piece.b - piece.a > 3 else { return }
        let L = g.len[piece.b] - g.len[piece.a]
        let t0 = g.tangent[piece.a], t3 = -g.tangent[piece.b]
        let k0 = g.curvature[piece.a], k3 = g.curvature[piece.b]
        let p0 = piece.curve.p0, p3 = piece.curve.p3
        let n = piece.b - piece.a
        let m = min(14, n - 1)
        let targets = (1...m).map { k -> Vec2 in g.p[piece.a + (k * n) / (m + 1)] }
        func deviation(_ c: Cubic) -> (Double, Double) {
            var worst = 0.0, sq = 0.0
            for q in targets {
                // Closest point by a coarse scan and one Newton step.
                var bt = 0.0, bd = Double.infinity
                for s in 0...12 { let t = Double(s) / 12, d = (c.point(t) - q).lengthSquared; if d < bd { bd = d; bt = t } }
                for _ in 0..<2 {
                    let d = c.point(bt) - q, v = c.d1(bt), w = c.d2(bt), den = v.dot(v) + d.dot(w)
                    if abs(den) > 1e-9 { bt = max(0, min(1, bt - d.dot(v) / den)) }
                }
                let e = (c.point(bt) - q).lengthSquared
                worst = max(worst, e); sq += e
            }
            return (worst.squareRoot(), sq / Double(targets.count))
        }
        let mu = 0.55 * strength, nu = 0.10 * strength
        func score(_ a: Double, _ b: Double) -> (Double, Double) {
            let c = Cubic(p0, p0 + t0 * a, p3 + t3 * b, p3)
            let d = deviation(c)
            let e0 = (c.curvature(0) - k0) * L * 0.35, e3 = (c.curvature(1) - k3) * L * 0.35
            let r = log(a / b)
            return (d.1 / (tolerance * tolerance) + mu * (min(e0 * e0, 4) + min(e3 * e3, 4)) + nu * r * r, d.0)
        }
        var a = piece.curve.c1.distance(to: p0), b = piece.curve.c2.distance(to: p3)
        a = max(a, 0.05 * L); b = max(b, 0.05 * L)
        var (best, worst) = score(a, b)
        var step = 0.12
        for _ in 0..<16 {
            var improved = false
            for (da, db) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0), (1.0, 1.0), (-1.0, -1.0), (1.0, -1.0), (-1.0, 1.0)] {
                let na = a * (1 + da * step), nb = b * (1 + db * step)
                if na < 0.08 * L || nb < 0.08 * L || na > 0.7 * L || nb > 0.7 * L { continue }
                let (s, w) = score(na, nb)
                if s < best && w <= max(tolerance * 1.1, piece.error * 1.05) { best = s; worst = w; a = na; b = nb; improved = true }
            }
            if !improved { step *= 0.5; if step < 0.008 { break } }
        }
        piece.curve = Cubic(p0, p0 + t0 * a, p3 + t3 * b, p3)
        piece.error = max(worst, 0)
    }

    /// Largest distance from the edge samples a...b to the curve.
    static func maxDeviation(_ c: Cubic, _ g: Guide, _ a: Int, _ b: Int) -> Double {
        let steps = max(8, min(64, b - a))
        let poly = (0...steps).map { c.point(Double($0) / Double(steps)) }
        var worst = 0.0
        for i in stride(from: a, through: b, by: max(1, (b - a) / 40)) {
            var d = Double.infinity
            for k in 1..<poly.count { d = min(d, Polygon.distance(g.p[i], poly[k - 1], poly[k])) }
            worst = max(worst, d)
        }
        return worst
    }

    /// Replaces each true corner with a small arc that meets both sides smoothly. Cusps and joins are left alone.
    static func round(_ f: inout Fitted, radius: Double) {
        let old = f.path, n = old.nodes.count
        guard radius > 0.15, n > 1 else { return }
        /// Parameter at a given distance along a segment, measured from its start.
        func parameter(_ c: Cubic, _ d: Double) -> Double {
            var run = 0.0, last = c.p0
            for k in 1...40 {
                let q = c.point(Double(k) / 40), l = q.distance(to: last)
                if run + l >= d { return (Double(k - 1) + (d - run) / max(l, 1e-9)) / 40 }
                run += l; last = q
            }
            return 1
        }
        func length(_ c: Cubic) -> Double { var r = 0.0, l = c.p0; for k in 1...40 { let q = c.point(Double(k) / 40); r += q.distance(to: l); l = q }; return r }
        func cubic(_ i: Int) -> Cubic {
            if !old.isLine(i) { return old.segment(i) }
            let a = old.nodes[i].point, b = old.nodes[(i + 1) % n].point
            return Cubic(a, Vec2.lerp(a, b, 1.0 / 3), Vec2.lerp(a, b, 2.0 / 3), b)
        }
        // Distance to trim on each side of every corner that is to be rounded.
        var cut = [Double](repeating: 0, count: n)
        for i in 0..<n where old.nodes[i].kind == .corner {
            let turn = abs(turnAngle(old.tangentIn(i), old.tangentOut(i)))
            guard turn > 0.25 else { continue }
            let room = 0.36 * min(length(cubic((i + n - 1) % n)), length(cubic(i)))
            // The sharper the corner, the smaller the arc, so no tip loses more than about a quarter of the radius.
            let half = min(turn, 2.6) / 2
            let r = min(radius, 0.25 * radius / max(1e-6, 1 / cos(half) - 1))
            cut[i] = min(r * tan(half), room)
        }
        guard cut.contains(where: { $0 > 0.1 }) else { return }
        var nodes: [Node] = [], samples: [Int] = []
        // Trim the segments first, then join the trimmed ends.
        var parts: [Cubic] = []
        for i in 0..<n {
            var c = cubic(i)
            let j = (i + 1) % n
            if cut[j] > 0.1 { let r = Cubic(c.p3, c.c2, c.c1, c.p0); c = c.split(1 - parameter(r, cut[j])).0 }
            if cut[i] > 0.1 { c = c.split(parameter(c, cut[i])).1 }
            parts.append(c)
        }
        for i in 0..<n {
            let into = parts[(i + n - 1) % n], out = parts[i]
            if cut[i] > 0.1 {
                let a = into.p3, b = out.p0
                let ta = (into.p3 - into.c2).normalized, tb = (out.c1 - out.p0).normalized
                let turn = min(2.6, abs(turnAngle(ta, tb)))
                let k = 4.0 / 3 * tan(turn / 4) * a.distance(to: b) / max(1e-6, 2 * sin(turn / 2))
                nodes.append(Node(point: a, handleIn: into.c2, handleOut: a + ta * k, kind: .smooth))
                nodes.append(Node(point: b, handleIn: b - tb * k, handleOut: out.c1, kind: .smooth))
                samples.append(f.nodeSample[i]); samples.append(f.nodeSample[i])
            } else {
                var node = old.nodes[i]
                let lineIn = old.isLine((i + n - 1) % n) && cut[(i + n - 1) % n] <= 0.1, lineOut = old.isLine(i) && cut[(i + 1) % n] <= 0.1
                node.handleIn = lineIn ? node.point : into.c2
                node.handleOut = lineOut ? node.point : out.c1
                nodes.append(node); samples.append(f.nodeSample[i])
            }
        }
        f = Fitted(path: BezierPath(nodes: nodes, isCounter: old.isCounter), nodeSample: samples)
    }

    /// Last look at the finished curves themselves: any extremum still without an anchor is divided in exactly,
    /// and spare anchors beside one are taken out.
    static func completeExtrema(_ fitted: inout Fitted, along edge: [Vec2], prominence: Double = BezierPath.extremumProminence, near gap: Double, tolerance: Double = 0.12) {
        let before = fitted.path.nodes, n = edge.count
        if fitted.path.insertExtrema(prominence: prominence) > 0 {
            var map: [Int] = [], k = 0
            for node in fitted.path.nodes {
                if k < before.count, node.point == before[k].point { map.append(fitted.nodeSample[k]); k += 1; continue }
                // A new anchor belongs to the closest edge sample between its neighbours.
                let from = map.last ?? 0
                var to = fitted.nodeSample[k % before.count]
                if to < from || (to == from && before.count == 1) { to += n }
                var best = from
                for i in from...to where edge[i % n].distance(to: node.point) < edge[best % n].distance(to: node.point) { best = i }
                map.append(best % n)
            }
            fitted.nodeSample = map
        }
        for i in fitted.path.tidyExtrema(near: gap, tolerance: tolerance, prominence: prominence) { fitted.nodeSample.remove(at: i) }
    }

    // MARK: Whole path

    struct Fitted {
        var path: BezierPath
        /// Edge sample at which each node sits, for tracing results back to the scan.
        var nodeSample: [Int]
    }

    static func path(for edge: RefinedEdge, sampleCount: Int, isCounter: Bool, settings s: RefineSettings) -> Fitted {
        struct Built { var pieces: [Piece]; var guide: Guide; var start: Int; var isNew: Set<Int> }
        var built: [Built] = []
        /// Closest two anchors may stand to each other when one of them marks an extremum.
        let gap = max(1, min(edge.scale, 60) * 0.04)
        for run in edge.runs {
            var pts = run.points
            var start = run.start
            let closed = edge.corners.isEmpty
            if closed {
                // Begin at an extremum if they are wanted, otherwise at the strongest bend: an anchor belongs there anyway.
                let probe = Guide(pts + [pts[0]], closed: true, scale: edge.scale)
                var at = 0
                if s.addExtrema, let e = probe.extrema(spacing: gap).first { at = e.index }
                else { for i in 0..<pts.count where abs(probe.curvature[i]) > abs(probe.curvature[at]) { at = i } }
                pts = Array(pts[at...] + pts[..<at])
                pts.append(pts[0])
                start = (start + at) % sampleCount
            }
            var g = Guide(pts, closed: closed, scale: edge.scale)
            var isNew = Set<Int>()
            var list: [Piece]
            if s.addExtrema {
                let marks = g.extrema(spacing: gap)
                // Compared with the anchors the edge gets on its own, to tell which extrema had none.
                let own = pieces(g, tolerance: edge.fitTolerance, scale: edge.scale).map { g.len[$0.a] }
                for e in marks where !own.contains(where: { abs($0 - g.len[e.index]) < gap }) { isNew.insert(e.index) }
                g = g.holding(marks)
                list = pieces(g, tolerance: edge.fitTolerance, scale: edge.scale, required: marks.map { $0.index })
            } else { list = pieces(g, tolerance: edge.fitTolerance, scale: edge.scale) }
            for i in list.indices {
                let f = fit(g, list[i].a, list[i].b, samples: 48, passes: 6)
                if f.1 < list[i].error * 1.2 + 0.02 { list[i].curve = f.0; list[i].error = f.1 }
                balance(&list[i], g, tolerance: edge.fitTolerance, strength: s.handleOptimization)
            }
            built.append(Built(pieces: list, guide: g, start: start, isNew: isNew))
        }

        // Even out nearly equal handles into symmetrical anchors.
        let closedLoop = edge.corners.isEmpty
        let snap = 1 + 0.45 * s.handleOptimization
        for r in built.indices where s.handleOptimization > 0.01 {
            let c = built[r].pieces.count
            for i in 0..<c where (i + 1 < c || (closedLoop && c > 1)) {
                let j = (i + 1) % c
                let A = built[r].pieces[i], B = built[r].pieces[j]
                let la = A.curve.c2.distance(to: A.curve.p3), lb = B.curve.c1.distance(to: B.curve.p0)
                guard la > 0.3, lb > 0.3, max(la, lb) / min(la, lb) < snap else { continue }
                let l = (la * lb).squareRoot()
                var na = A.curve, nb = B.curve
                na.c2 = na.p3 + (A.curve.c2 - A.curve.p3).normalized * l
                nb.c1 = nb.p0 + (B.curve.c1 - B.curve.p0).normalized * l
                let g = built[r].guide
                let ea = maxDeviation(na, g, A.a, A.b), eb = maxDeviation(nb, g, B.a, B.b)
                if ea <= max(edge.fitTolerance, A.error * 1.05), eb <= max(edge.fitTolerance, B.error * 1.05) {
                    built[r].pieces[i].curve = na; built[r].pieces[j].curve = nb
                }
            }
        }

        var nodes: [Node] = [], samples: [Int] = []
        let runCount = built.count
        for r in 0..<runCount {
            let b = built[r]
            for (i, piece) in b.pieces.enumerated() {
                let prev: Cubic
                let kind: NodeKind
                if i > 0 {
                    prev = b.pieces[i - 1].curve
                    kind = .smooth
                } else {
                    prev = built[(r + runCount - 1) % runCount].pieces.last!.curve
                    kind = closedLoop ? .smooth : (abs(edge.corners[r].turn) > 1.75 ? .cusp : .corner)
                }
                var node = Node(point: piece.curve.p0, handleIn: prev.c2, handleOut: piece.curve.c1, kind: kind)
                if kind == .smooth {
                    let li = node.handleIn.distance(to: node.point), lo = node.handleOut.distance(to: node.point)
                    if abs(li - lo) <= 0.02 * max(li, lo) { node.kind = .symmetric }
                }
                if b.isNew.contains(piece.a) { node.inserted = true }
                nodes.append(node)
                samples.append((b.start + piece.a) % sampleCount)
            }
        }

        // Dead-straight sides between two corners need no handles.
        let count = nodes.count
        if count > 1 {
            for i in 0..<count {
                let j = (i + 1) % count
                guard !nodes[i].kind.isSmooth, !nodes[j].kind.isSmooth else { continue }
                let a = nodes[i].point, b = nodes[j].point
                let l = a.distance(to: b)
                guard l > 0.5 else { nodes[i].handleOut = a; nodes[j].handleIn = b; continue }
                let c = Cubic(a, nodes[i].handleOut, nodes[j].handleIn, b)
                var bow = 0.0
                for k in 1..<8 { bow = max(bow, abs((c.point(Double(k) / 8) - a).cross((b - a).normalized))) }
                if bow < min(0.3 * edge.fitTolerance, 0.012 * l) { nodes[i].handleOut = a; nodes[j].handleIn = b }
            }
        }
        var fitted = Fitted(path: BezierPath(nodes: nodes, isCounter: isCounter), nodeSample: samples)
        if s.cornerRounding > 0.4 { round(&fitted, radius: min(edge.scale, 60) * 0.42 * (s.cornerRounding - 0.4) / 0.6) }
        if s.addExtrema {
            var refined = [Vec2](repeating: .zero, count: sampleCount)
            for run in edge.runs { for (i, q) in run.points.enumerated() { refined[(run.start + i) % sampleCount] = q } }
            completeExtrema(&fitted, along: refined, near: gap)
        }
        return fitted
    }
}
