import Foundation

/// An intentional corner found on an edge.
struct Corner {
    /// Sample index on the edge.
    var index: Int
    /// Signed turn in radians.
    var turn: Double
    var point: Vec2
}

/// A refined run of edge between two corners, or a whole closed edge if it has none.
struct RefinedRun {
    var points: [Vec2]
    /// Index on the profile's edge of the first point.
    var start: Int
}

struct RefinedEdge {
    var corners: [Corner]
    var runs: [RefinedRun]
    /// Curve fitting tolerance suited to this edge, in pixels.
    var fitTolerance: Double
    var scale: Double
}

enum EdgeRefiner {

    // MARK: Corners

    static func corners(_ p: EdgeProfile, settings s: RefineSettings) -> [Corner] {
        let n = p.edge.count
        // Sensitivity slides both tests: the smallest turn that counts, and how concentrated it must be.
        let minTurn = (74 - 50 * s.cornerSensitivity) * .pi / 180
        let concentration = 0.80 - 0.32 * s.cornerSensitivity
        var found: [Corner] = []
        var i = 0
        while i < n {
            let t1 = p.turnMid[i]
            let mag = abs(t1)
            if mag >= minTurn {
                let r = max(2, Int((max(2, p.armMid[i] * 0.55) / p.step).rounded()))
                var isPeak = true
                for k in 1...r {
                    let a = p.turnMid[(i + k) % n], b = p.turnMid[(i - k + n) % n]
                    if (a * t1 > 0 && abs(a) > mag) || (b * t1 > 0 && abs(b) >= mag) { isPeak = false; break }
                }
                if isPeak {
                    // Sharpest spot nearby at the finest scale.
                    var best = i, bestV = 0.0
                    let sign: Double = t1 > 0 ? 1 : -1
                    let q = max(1, Int(p.armMid[i] * 0.45 / p.step))
                    for k in -q...q {
                        let j = ((i + k) % n + n) % n
                        let v = p.turnShort[j] * sign
                        if v > bestV { bestV = v; best = j }
                    }
                    // A round bend keeps about half its turn at half the arm length. A corner keeps nearly all.
                    let concentrated = bestV / mag >= concentration
                    // Ripples vanish when measured with long arms, real corners do not.
                    let persists = p.turnLong[i] * t1 > 0 && abs(p.turnLong[i]) >= 0.55 * min(mag, 1.6)
                    // The step at this spot has to stand clear of the local roughness.
                    let clear = mag * p.armMid[i] * 0.25 > p.roughness[i] * 1.6
                    // On a round dot every spot turns alike. A corner stands out from the edge on at least one side.
                    let side = max(1, Int((p.armMid[i] * 1.25 / p.step).rounded()))
                    let calm = min(max(0, sign * p.turnMid[(i + side) % n]), max(0, sign * p.turnMid[((i - side) % n + n) % n]))
                    let standsOut = mag >= calm * (1.75 - 0.55 * s.cornerSensitivity)
                    if concentrated && persists && clear && standsOut { found.append(Corner(index: best, turn: t1, point: p.base[best])) }
                }
            }
            i += 1
        }
        found.sort { $0.index < $1.index }
        // Drop doubles that landed on nearly the same spot.
        var out: [Corner] = []
        for c in found {
            if let l = out.last, Double(c.index - l.index) * p.step < max(1.6, p.armMid[c.index] * 0.3), l.turn * c.turn > 0 {
                if abs(c.turn) > abs(l.turn) { out[out.count - 1] = c }
            } else { out.append(c) }
        }
        if out.count > 1, let f = out.first, let l = out.last,
           Double(f.index + n - l.index) * p.step < max(1.6, p.armMid[f.index] * 0.3), f.turn * l.turn > 0 {
            if abs(f.turn) > abs(l.turn) { out.removeLast() } else { out.removeFirst() }
        }
        return out
    }

    // MARK: Refinement

    static func refine(_ p: EdgeProfile, settings s: RefineSettings, pen: Double, strokes: [DetailStroke]) -> RefinedEdge {
        let n = p.edge.count, h = p.step

        // 1. How long a ripple may be, and how far the edge may move, at every sample.
        let reach = 0.33 * exp(2.9 * s.curveSmoothness)          // ripple length relative to stroke width
        let floorLength = 5 + 12 * s.curveSmoothness
        let shift = 0.022 + 0.095 * (1 - s.shapePreservation)    // limit relative to stroke width
        let trust = 1.2 + 2.6 * (1 - s.detailPreservation)       // multiples of measured roughness
        let bendRoom = 2.5 + 1.3 * (1 - s.detailPreservation)

        var wave = [Double](repeating: 0, count: n), limit = wave
        let bend = EdgeAnalyzer.runningMax((0..<n).map { max(abs(p.turnLong[$0]) / p.armLong[$0], 1e-4) }, radius: max(1, Int(p.scale * 0.12 / h)))
        for i in 0..<n {
            let w = min(max(p.width[i], 2), pen * 1.3)
            // A ripple can only be told from a real bend if it is shorter than that bend.
            var L = max(floorLength, reach * w)
            L = max(4, min(L, bendRoom / bend[i]))
            var tau = max(0.6, shift * w)
            tau = min(tau, 0.45 + trust * p.roughness[i])
            // Hairlines and tight gaps get a stricter limit so strokes never thin out or touch.
            tau = min(tau, max(0.35, 0.16 * p.width[i]), max(0.2, 0.3 * p.gap[i]))
            wave[i] = L; limit[i] = tau
        }
        if !strokes.isEmpty {
            for i in 0..<n {
                var k = 0.0
                for d in strokes {
                    let r = p.edge[i].distance(to: d.center) / max(d.radius, 1e-6)
                    if r < 1 { let f = d.strength * min(1, 2 * (1 - r)); if abs(f) > abs(k) { k = f } }
                }
                if k < 0 { wave[i] *= 1 + 0.75 * k; limit[i] = max(0.2, limit[i] * (1 + 0.8 * k)) }
                if k > 0 { wave[i] = min(wave[i] * (1 + 1.6 * k), 5 / bend[i]); limit[i] *= 1 + 1.4 * k }
            }
        }
        // Ease between neighbouring settings so the change itself leaves no mark.
        let ease = max(1, Int(max(3, p.scale * 0.2) / h))
        wave = EdgeAnalyzer.boxBlur(wave.map { log($0) }, radius: ease).map { exp($0) }

        var corners = self.corners(p, settings: s)
        let tolerance = fitTolerance(p, s, pen: pen)

        // Corner rounding: a weak turn, or a small step on an otherwise calm edge, was not meant as a corner.
        // It joins the curve on either side, with extra room to relax into it.
        if s.cornerRounding > 0.01, !corners.isEmpty {
            let weak = (36 + 100 * min(s.cornerRounding, 0.5)) * .pi / 180
            var soft: [Corner] = []
            corners.removeAll { c in
                let i = c.index
                // Stroke ends, joins and the tips of hairlines are always meant.
                let end = p.width[i] < 0.55 * p.scale && abs(c.turn) > 0.8
                let drop = abs(c.turn) < weak && !end
                if drop { soft.append(c) }
                return drop
            }
            for c in soft {
                let reach = Int((p.armMid[c.index] * 1.3 / h).rounded())
                for d in -reach...reach {
                    let i = ((c.index + d) % n + n) % n
                    let f = 1 - Double(abs(d)) / Double(reach + 1)
                    let k = f * min(1, s.cornerRounding * 1.6)
                    wave[i] = min(wave[i] * (1 + 1.8 * k), max(wave[i], 5.5 / bend[i]))
                    limit[i] = min(limit[i] * (1 + 1.6 * k), max(limit[i], 0.09 * min(p.width[i], pen * 1.3)))
                }
            }
        }
        if s.strokeStraightness > 0.01 { steady(p, corners: corners, amount: s.strokeStraightness, shift: shift, pen: pen, wave: &wave, limit: &limit) }

        guard !corners.isEmpty else {
            let pts = settle(count: n, limit: limit, edge: p.edge) { w in
                Fairing.closed(p.edge, weights: w, wavelength: wave, step: h)
            }
            let run = offset(pts, closed: true, p, start: 0, amount: s.strokeThickness / 2)
            return RefinedEdge(corners: [], runs: [RefinedRun(points: run, start: 0)], fitTolerance: tolerance, scale: p.scale)
        }

        // 2. First pass with free ends. The scanner blurs the last pixel or so of every corner,
        //    so those samples are ignored and each side is carried on to where it was heading.
        struct Span { var a: Int; var count: Int }
        let k = corners.count
        let spans: [Span] = (0..<k).map { c in
            let a = corners[c].index
            var b = corners[(c + 1) % k].index
            if b <= a { b += n }
            return Span(a: a, count: b - a + 1)
        }
        let blur = 1.3
        func trim(_ count: Int) -> Int { min(Int((blur / h).rounded(.up)), max(0, (count - 6) / 4)) }
        func slice(_ v: [Double], _ s: Span) -> [Double] { (0..<s.count).map { v[(s.a + $0) % n] } }
        func slice(_ v: [Vec2], _ s: Span) -> [Vec2] { (0..<s.count).map { v[(s.a + $0) % n] } }

        var leaving = [(Vec2, Vec2)](repeating: (.zero, .zero), count: k)   // position and direction leaving corner c
        var arriving = leaving                                             // position and direction arriving at corner c
        for c in 0..<k {
            let sp = spans[c], t = trim(sp.count)
            let q = slice(p.edge, sp)
            var w = [Double](repeating: 1, count: sp.count)
            for j in 0..<t { w[j] = 1e-6; w[sp.count - 1 - j] = 1e-6 }
            let r = sp.count >= 8 ? Fairing.open(q, weights: w, wavelength: slice(wave, sp).map { min($0, max(4, Double(sp.count) * h * 0.8)) }, step: h) : q
            let g = max(1, min(sp.count / 3, Int((1.5 / h).rounded(.up))))
            leaving[c] = (r[min(t, r.count - 1)], (r[min(t + g, r.count - 1)] - r[min(t, r.count - 1)]).normalized)
            let e = r.count - 1 - min(t, r.count - 1)
            arriving[(c + 1) % k] = (r[e], (r[e] - r[max(0, e - g)]).normalized)
        }
        // Two corners facing each other across a pixel or two of ink mark a join that must not be cut.
        var tight = [Bool](repeating: false, count: k)
        for a in 0..<k { for b in 0..<a where p.edge[corners[a].index].distance(to: p.edge[corners[b].index]) < 2.6 {
            let apart = abs(corners[a].index - corners[b].index)
            if Double(min(apart, n - apart)) * h > 5 { tight[a] = true; tight[b] = true }
        } }
        for c in 0..<k {
            let raw = p.edge[corners[c].index]
            var target = raw
            let (pa, da) = arriving[c], (pb, db) = leaving[c]
            let den = da.cross(db)
            if abs(den) > 0.17 {
                let t = (pb - pa).cross(db) / den
                let x = pa + da * t
                let u = (x - pb).dot(db)
                // Only a point ahead of the incoming side and behind the outgoing side is a real corner.
                if t > -1, u < 1 { target = x } else { target = raw }
            }
            // A corner may be restored by no more than the scanner took off.
            // Where two strokes nearly touch, or a join is only a pixel or two wide, it stays well short of the other side.
            let at = corners[c].index
            let room = corners[c].turn > 0 ? p.gap[at] : p.width[at]
            tight[c] = tight[c] || room < 3
            let reachOut = tight[c] ? 0 : min(1.6 + 0.35 * limit[at], 0.35 * room - 0.35)
            let d = target - raw
            corners[c].point = d.length > reachOut ? raw + d.normalized * reachOut : target
        }

        // 3. Second pass with the corners pinned.
        var runs: [RefinedRun] = []
        for c in 0..<k {
            // The scan is followed right up to a tight join; elsewhere the blurred last pixel is skipped.
            let sp = spans[c], t = (tight[c] ? 1 : trim(sp.count), tight[(c + 1) % k] ? 1 : trim(sp.count))
            var q = slice(p.edge, sp)
            q[0] = corners[c].point
            q[sp.count - 1] = corners[(c + 1) % k].point
            let lim = slice(limit, sp)
            let wv = slice(wave, sp).map { min($0, max(4, Double(sp.count) * h * 0.9)) }
            var pts: [Vec2]
            if sp.count < 7 {
                pts = q
            } else {
                pts = settle(count: sp.count, limit: lim, edge: q, pinned: t) { w in
                    Fairing.open(q, weights: w, wavelength: wv, step: h)
                }
                pts[0] = q[0]; pts[sp.count - 1] = q[sp.count - 1]
            }
            runs.append(RefinedRun(points: pts, start: sp.a))
        }

        // 4. Optional change of stroke weight.
        if abs(s.strokeThickness) > 1e-6 {
            let amount = s.strokeThickness / 2
            let ends = runs.map { r -> (Vec2, Vec2) in
                let g = min(3, r.points.count - 1)
                return ((r.points[g] - r.points[0]).normalized, (r.points[r.points.count - 1] - r.points[r.points.count - 1 - g]).normalized)
            }
            var moved = runs.map { offset($0.points, closed: false, p, start: $0.start, amount: amount) }
            for c in 0..<k {
                let prev = (c + k - 1) % k
                let n1 = -(ends[prev].1.inwardNormal), n2 = -(ends[c].0.inwardNormal)
                let i = corners[c].index
                let amt = clampOffset(amount, p, i)
                let m = n1 + n2, l = max(0.35, m.lengthSquared / 2)
                let q = corners[c].point + m * (amt / l)
                corners[c].point = q
                moved[c][0] = q
                moved[prev][moved[prev].count - 1] = q
            }
            for c in 0..<k { runs[c].points = moved[c] }
        }
        return RefinedEdge(corners: corners, runs: runs, fitTolerance: tolerance, scale: p.scale)
    }

    /// Finds long stretches that already lie close to one clean sweep and lets them settle onto it.
    /// The sweep is a parabola, so a stem that leans or bows keeps its lean and its bow; only the waver goes.
    private static func steady(_ p: EdgeProfile, corners: [Corner], amount: Double, shift: Double, pen: Double, wave: inout [Double], limit: inout [Double]) {
        let n = p.edge.count, h = p.step
        let shortest = Int((max(2.2 * min(p.scale, pen), 14) / h).rounded())
        guard shortest * 2 < n else { return }
        let bounds = corners.isEmpty ? [(0, n)] : corners.indices.map { c -> (Int, Int) in
            let a = corners[c].index
            let b = corners[(c + 1) % corners.count].index
            return (a, b > a ? b : b + n)
        }
        let skip = max(1, Int((1.5 / h).rounded()))
        /// Largest distance from the best parabola through samples a...b.
        func stray(_ a: Int, _ b: Int) -> Double {
            let m = b - a, stepBy = max(1, m / 60)
            var s0 = 0.0, s2 = 0.0, s4 = 0.0
            var x0 = Vec2.zero, x1 = Vec2.zero, x2 = Vec2.zero
            var i = a
            while i <= b {
                let t = 2 * Double(i - a) / Double(m) - 1, q = p.base[i % n]
                s0 += 1; s2 += t * t; s4 += t * t * t * t
                x0 += q; x1 += q * t; x2 += q * (t * t)
                i += stepBy
            }
            // The odd sums are close to zero on an even grid, which leaves a line and a small 2 × 2 system.
            let det = s0 * s4 - s2 * s2
            guard det > 1e-9 else { return .infinity }
            let c0 = (x0 * s4 - x2 * s2) * (1 / det), c1 = x1 * (1 / max(s2, 1e-9)), c2 = (x2 * s0 - x0 * s2) * (1 / det)
            var worst = 0.0
            i = a
            while i <= b {
                let t = 2 * Double(i - a) / Double(m) - 1
                let along = (c1 + c2 * (2 * t)).normalized
                worst = max(worst, abs((p.base[i % n] - (c0 + c1 * t + c2 * (t * t))).cross(along)))
                i += stepBy
            }
            return worst
        }
        for (from, to) in bounds {
            var a = from + skip
            let end = to - skip
            while end - a >= shortest {
                let w = min(p.width[a % n], pen * 1.3)
                let allowed = min(amount * 0.13 * w, 2.4 * shift * w)
                if stray(a, a + shortest) > allowed { a += max(1, shortest / 6); continue }
                // Grow the stretch for as long as one sweep still describes it.
                var lo = a + shortest, hi = end
                if stray(a, hi) <= allowed { lo = hi } else {
                    while hi - lo > max(2, shortest / 12) { let mid = (lo + hi) / 2; if stray(a, mid) <= allowed { lo = mid } else { hi = mid } }
                }
                let length = Double(lo - a) * h
                for i in a...lo {
                    let k = i % n
                    // Ease in at both ends, so the stretch runs on into the curve beyond it.
                    let edge = min(1, Double(min(i - a, lo - i)) / (0.12 * Double(lo - a) + 1))
                    wave[k] = max(wave[k], wave[k] + (length * 0.9 - wave[k]) * edge)
                    limit[k] = max(limit[k], min(allowed, 0.16 * p.width[k], max(0.35, 0.3 * p.gap[k])) * edge)
                }
                a = lo + 1
            }
        }
    }

    static func fitTolerance(_ p: EdgeProfile, _ s: RefineSettings, pen: Double) -> Double {
        let unit = max(0.6, min(4, pow(min(p.scale, pen * 1.3) / 26, 0.7)))
        let t = 0.13 * exp(2.35 * s.anchorReduction) * unit
        let cap = max(0.3, 0.7 * (0.022 + 0.095 * (1 - s.shapePreservation)) * min(p.scale, pen * 1.3))
        return max(0.08, min(t, cap))
    }

    /// Solves repeatedly, tightening its hold wherever the curve drifts past the allowed shift.
    /// Features taller than the limit therefore survive, however short they are.
    private static func settle(count: Int, limit: [Double], edge: [Vec2], pinned: (Int, Int)? = nil, _ solve: ([Double]) -> [Vec2]) -> [Vec2] {
        var w = [Double](repeating: 1, count: count)
        if let t = pinned {
            for j in 0..<t.0 { w[j] = 1e-6 }
            for j in 0..<t.1 { w[count - 1 - j] = 1e-6 }
            w[0] = 1e9; w[count - 1] = 1e9
        }
        var r = solve(w)
        for _ in 0..<9 {
            var worst = 0.0
            for i in 0..<count {
                if let t = pinned, i < t.0 || i >= count - t.1 { continue }
                let a = r[max(0, i - 1)], b = r[min(count - 1, i + 1)]
                let d = abs((edge[i] - r[i]).cross((b - a).normalized))
                let x = d / limit[i]
                if x > 1 {
                    worst = max(worst, x)
                    w[i] *= min(40, pow(x, 2.5) * 1.3)
                }
            }
            if worst < 1.04 { break }
            r = solve(w)
        }
        return r
    }

    private static func clampOffset(_ a: Double, _ p: EdgeProfile, _ i: Int) -> Double {
        a < 0 ? -min(-a, 0.35 * p.width[i]) : min(a, 0.4 * p.gap[i])
    }

    private static func offset(_ pts: [Vec2], closed: Bool, _ p: EdgeProfile, start: Int, amount: Double) -> [Vec2] {
        guard abs(amount) > 1e-6 else { return pts }
        let n = pts.count, m = p.edge.count
        return (0..<n).map { i in
            let a = closed ? pts[(i - 1 + n) % n] : pts[max(0, i - 1)]
            let b = closed ? pts[(i + 1) % n] : pts[min(n - 1, i + 1)]
            let out = -((b - a).normalized.inwardNormal)
            return pts[i] + out * clampOffset(amount, p, (start + i) % m)
        }
    }
}
