import Foundation

/// Draws an outline the way a lettering artist would: corners and extrema are set first, one curve runs between
/// each pair, and all of them are fitted together.
///
/// The fit listens to the edge as a whole. A bump, a nick or a ragged spot pulls on it so little that the curve
/// carries straight on, while a real change of shape is long enough to be followed.
enum MasterFitter {

    /// How closely the scan is followed, all relative to the stroke width at each spot.
    struct Rules {
        /// Lasting difference from the scan that still counts as the same shape.
        var tolerance: Double
        /// Longest and tallest irregularity that is taken for a flaw and drawn over.
        var bumpLength: Double
        var bumpHeight: Double
        /// Smallest turn-back that counts as an extremum.
        var prominence: Double
        /// How far a worn corner may be carried on to where its two sides meet.
        var completion: Double
        /// Length of ripple ignored while looking for structure.
        var ripple: Double
        /// How far past the tolerance a stretch may go before it gets a corner, and before it gets an in-between anchor.
        var patience: Double
        var reserve: Double
        /// How evenly curvature runs through smooth anchors.
        var flow: Double
        /// Smallest turn that may become a corner where the shape needs an anchor.
        var cornerTurn: Double
        /// Height of a waver along a stroke that may be steadied, relative to its width.
        var waver: Double
        /// Sides that bow less than this share of their length are drawn straight.
        var straight: Double
        /// How far a stroke may leave the scan to run on in one clean sweep, relative to its width.
        var sweep: Double
        /// Length over which a stroke is steadied, in stroke widths.
        var stiffness: Double

        init(_ s: RefineSettings) {
            let smooth = s.curveSmoothness, fewer = s.anchorReduction, loose = 1 - s.shapePreservation, plain = 1 - s.detailPreservation
            tolerance = (0.012 + 0.030 * fewer + 0.030 * loose) * (0.9 + 0.33 * s.strokeStraightness)
            bumpLength = 0.35 + 1.5 * smooth
            bumpHeight = 0.05 + 0.44 * plain
            prominence = 0.010 + 0.022 * fewer
            completion = 0.08 + 0.22 * plain
            ripple = 0.5 + 2.0 * smooth
            patience = 1.3
            reserve = 0.9 + 1.4 * fewer
            flow = 0.03 + 0.35 * s.handleOptimization
            cornerTurn = 0.75 - 0.5 * s.cornerSensitivity
            waver = 0.02 + 0.09 * s.strokeStraightness
            straight = 0.006 + 0.020 * s.strokeStraightness
            sweep = 0.036 + 0.144 * s.strokeStraightness
            stiffness = 2.4 + 12 * s.strokeStraightness
        }
    }

    struct Knot {
        enum Kind { case corner, upright, level, free }
        var kind: Kind
        /// Place on the scanned edge, in samples.
        var sample: Double
        var p: Vec2
        /// Direction of travel through a smooth anchor.
        var dir = Vec2(1, 0)
        var hin = 0.0, hout = 0.0
        /// Handles of a corner, measured from the corner.
        var vin = Vec2.zero, vout = Vec2.zero
        /// Directions in which the edge meets a corner. Its handles may not stray far from them, or the tip would curl.
        var aimIn = Vec2.zero, aimOut = Vec2.zero
        /// Fixed directions for the handles of a corner, once chosen.
        var lockIn: Vec2?, lockOut: Vec2?
        var home = Vec2.zero
        /// How far a corner may move from the scan.
        var reach = 0.0
        var turn = 0.0

        var isSmooth: Bool { kind != .corner }
        var into: Vec2 { kind == .corner ? p + vin : p - dir * hin }
        var out: Vec2 { kind == .corner ? p + vout : p + dir * hout }
        var count: Int {
            switch kind {
            case .corner: return 2 + (lockIn == nil ? 2 : 1) + (lockOut == nil ? 2 : 1)
            case .free: return 5
            default: return 4
            }
        }
    }

    /// What the samples of one segment ask of the eight numbers that shape it.
    struct Part {
        let curve: Cubic
        var fill = 0
        /// Position of each number in the whole system, and the direction in which it moves its control point.
        var idx: [Int] = [], size = 0
        private var vec: [Vec2] = [], role: [Int] = []
        var A = [Double](repeating: 0, count: 64), g = [Double](repeating: 0, count: 8), count = 0.0

        init(_ c: Cubic, _ i: Int, _ knots: [Knot], _ first: [Int], _ m: Int) {
            curve = c
            func put(_ at: Int, _ v: Vec2, _ r: Int) { idx.append(at); vec.append(v); role.append(r) }
            let e = (i + 1) % m, a = knots[i], b = knots[e]
            if first[i] >= 0 {
                let o = first[i]
                put(o, Vec2(1, 0), 0); put(o + 1, Vec2(0, 1), 0)
                if a.kind == .corner {
                    let at = o + 2 + (a.lockIn == nil ? 2 : 1)
                    if let l = a.lockOut { put(at, l, 1) } else { put(at, Vec2(1, 0), 1); put(at + 1, Vec2(0, 1), 1) }
                } else {
                    put(o + 3, a.dir, 1)
                    if a.kind == .free { put(o + 4, Vec2(-a.dir.y, a.dir.x) * a.hout, 1) }
                }
            }
            if first[e] >= 0 {
                let o = first[e]
                put(o, Vec2(1, 0), 3); put(o + 1, Vec2(0, 1), 3)
                if b.kind == .corner {
                    if let l = b.lockIn { put(o + 2, l, 2) } else { put(o + 2, Vec2(1, 0), 2); put(o + 3, Vec2(0, 1), 2) }
                } else {
                    put(o + 2, -b.dir, 2)
                    if b.kind == .free { put(o + 4, Vec2(b.dir.y, -b.dir.x) * b.hin, 2) }
                }
            }
            size = idx.count
        }
        @inline(__always)
        mutating func gather(_ nx: Double, _ ny: Double, _ w0: Double, _ w1: Double, _ w2: Double, _ w3: Double, _ r: Double, _ weight: Double, _ J: UnsafeMutableBufferPointer<Double>) {
            count += 1
            for a in 0..<size {
                let b = role[a] == 0 ? w0 : role[a] == 1 ? w1 : role[a] == 2 ? w2 : w3
                J[a] = (nx * vec[a].x + ny * vec[a].y) * b
            }
            A.withUnsafeMutableBufferPointer { A in g.withUnsafeMutableBufferPointer { g in
                for a in 0..<size {
                    let ja = J[a] * weight
                    g[a] += ja * r
                    for b in 0..<size { A[a * 8 + b] += ja * J[b] }
                }
            } }
        }
    }

    // MARK: The outline being drawn

    final class Outline {
        let q: [Vec2]
        let n: Int
        let step: Double
        /// Stroke width behind each sample, kept within reason.
        let w: [Double]
        /// 0 where the scan is not to be believed.
        var trust: [Double]
        /// Scales what may be smoothed away: below 1 where the user protects detail.
        let give: [Double]
        let rules: Rules
        /// Lasting distance from the scan that is still the same shape, at each sample.
        let tol: [Double]
        var knots: [Knot] = []
        /// Raises the wish for even curvature while strokes are being swept.
        var ease = 1.0
        /// For every sample, the segment it belongs to and its place on it.
        var seg: [Int], t: [Double], dev: [Double]

        /// Copies of `seg`, `t` and `dev` to go back to when a step makes things worse.
        private var oldSeg: [Int], oldT: [Double], oldDev: [Double]
        private func save(_ list: [Int]) { for i in list { for k in samples(i) { let j = k >= n ? k - n : k; oldSeg[j] = seg[j]; oldT[j] = t[j]; oldDev[j] = dev[j] } } }
        private func recall(_ list: [Int]) { for i in list { for k in samples(i) { let j = k >= n ? k - n : k; seg[j] = oldSeg[j]; t[j] = oldT[j]; dev[j] = oldDev[j] } } }

        init(_ q: [Vec2], step: Double, width: [Double], trust: [Double], give: [Double], pen: Double, rules: Rules) {
            self.q = q; n = q.count; self.step = step; w = width; self.trust = trust; self.give = give; self.rules = rules
            tol = q.indices.map { max(0.6, rules.tolerance * max(width[$0], 0.55 * pen)) * give[$0] }
            seg = [Int](repeating: 0, count: q.count); t = [Double](repeating: 0, count: q.count); dev = t
            oldSeg = seg; oldT = t; oldDev = t
        }

        func wrap(_ i: Int) -> Int { ((i % n) + n) % n }
        func curve(_ i: Int) -> Cubic {
            let a = knots[i], b = knots[(i + 1) % knots.count]
            return Cubic(a.p, a.out, b.into, b.p)
        }
        func span(_ i: Int) -> Double {
            let a = knots[i].sample, b = knots[(i + 1) % knots.count].sample
            let d = b - a
            return (d > 0 ? d : d + Double(n)) * step
        }
        /// Samples from knot i to the next one.
        func samples(_ i: Int) -> ClosedRange<Int> {
            let a = Int(knots[i].sample.rounded(.up))
            var b = Int(knots[(i + 1) % knots.count].sample.rounded(.down))
            if Double(b) <= knots[i].sample || knots.count == 1 { b += n }
            return a...max(a, b)
        }

        /// Gives every sample a first place on the segments, by distance along the edge.
        func assign(_ list: [Int]) {
            for i in list {
                let a = knots[i].sample, l = max(1e-9, span(i) / step)
                for k in samples(i) { let j = wrap(k); seg[j] = i; t[j] = max(0, min(1, (Double(k) - a) / l)) }
            }
        }

        /// Moves every sample to the closest place on the curves and notes how far off it is.
        func project(_ list: [Int]) {
            let m = knots.count
            let curves = list.count == m ? (0..<m).map { curve($0) } : []
            for i in list {
                for k in samples(i) {
                    let j = wrap(k)
                    var s = seg[j], u = t[j]
                    var c = curves.isEmpty ? curve(s) : curves[s]
                    for round in 0..<3 {
                        let d = c.point(u) - q[j], v = c.d1(u), a = c.d2(u)
                        var den = v.dot(v) + d.dot(a)
                        if den < 0.3 * v.dot(v) { den = v.dot(v) }
                        guard den > 1e-12 else { break }
                        u -= max(-0.25, min(0.25, d.dot(v) / den))
                        // A sample that runs off the end of one curve belongs to the next, except around a corner.
                        if u > 1 {
                            let e = (s + 1) % m
                            if round < 2, m > 1, knots[e].isSmooth, list.contains(e) || curves.count == m { s = e; u = min(0.2, max(0, (u - 1) * 0.5)); c = curves.isEmpty ? curve(s) : curves[s] } else { u = 1 }
                        } else if u < 0 {
                            if round < 2, m > 1, knots[s].isSmooth, list.contains((s + m - 1) % m) || curves.count == m { s = (s + m - 1) % m; u = max(0.8, min(1, 1 + u * 0.5)); c = curves.isEmpty ? curve(s) : curves[s] } else { u = 0 }
                        }
                    }
                    seg[j] = s; t[j] = u
                    let v = c.d1(u), l = v.length
                    let d = q[j] - c.point(u)
                    dev[j] = l > 1e-9 && u > 0 && u < 1 ? v.cross(d) / l : (v.cross(d) < 0 ? -d.length : d.length)
                }
            }
        }

        // MARK: Fitting everything at once

        /// Gauss-Newton on all anchors in `free` together. Distances are measured across the edge, and samples that
        /// disagree with everything around them lose their say as `sharpness` rises.
        func solve(_ free: [Int], rounds: Int, from c0: Double, to c1: Double) {
            let m = knots.count
            let isFree = Set(free)
            // Segments touched by a free anchor.
            let touched = m == 1 ? [0] : (0..<m).filter { isFree.contains($0) || isFree.contains(($0 + 1) % m) }
            guard !touched.isEmpty else { return }
            // Parameters in order around the outline, so the system stays banded.
            var first = [Int](repeating: -1, count: m), size = 0
            // Start after a fixed anchor if there is one.
            let start = (0..<m).first { !isFree.contains($0) } ?? 0
            for o in 0..<m { let k = (start + o) % m; if isFree.contains(k) { first[k] = size; size += knots[k].count } }
            guard size > 0 else { return }
            var low = [Int](repeating: 0, count: size)
            for i in 0..<size { low[i] = i }
            func link(_ a: Int, _ b: Int) {
                guard first[a] >= 0, first[b] >= 0 else { return }
                let l = min(first[a], first[b])
                for k in [a, b] { for j in 0..<knots[k].count { low[first[k] + j] = min(low[first[k] + j], l) } }
            }
            for i in touched { link(i, (i + 1) % m) }
            // Curvature ties reach one anchor further.
            for i in 0..<m where first[i] >= 0 && knots[i].isSmooth && m > 2 { link((i + m - 1) % m, i); link(i, (i + 1) % m); link((i + m - 1) % m, (i + 1) % m) }
            for k in free { link(k, k) }
            var offset = [Int](repeating: 0, count: size + 1)
            for i in 0..<size { offset[i + 1] = offset[i] + (i - low[i] + 1) }
            var damp = 1e-3

            /// Everything the fit weighs up, at the present state. Mirrors the terms assembled below.
            func cost(_ c: Double, _ mass: [Double]) -> Double {
                var sum = 0.0
                for i in touched { for k in samples(i) {
                    let j = wrap(k)
                    guard trust[j] > 0 else { continue }
                    let cc = max(0.45, c * w[j]) * give[j], x = dev[j] / cc
                    sum += trust[j] * cc * cc * log(1 + x * x)
                } }
                for i in touched {
                    let L = span(i), e = (i + 1) % m, h = 0.36 * L, lam = Self.handle * ease * max(4, mass[i])
                    let a = knots[i], b = knots[e]
                    if first[i] >= 0 { let d = (a.isSmooth ? a.hout : a.vout.length) - h; sum += lam * d * d }
                    if first[e] >= 0 { let d = (b.isSmooth ? b.hin : b.vin.length) - h; sum += lam * d * d }
                }
                if m > 1 { for k in 0..<m where knots[k].isSmooth && first[k] >= 0 { sum += ease * rules.flow * max(4, min(mass[(k + m - 1) % m], mass[k])) * jump(k) * jump(k) } }
                for k in free { let (d, hold) = drift(k); sum += hold.x * d.x * d.x + hold.y * d.y * d.y }
                return sum
            }
            project(touched)
            var now = 0.0
            var place = [Int](repeating: -1, count: m)
            for (x, i) in touched.enumerated() { place[i] = x }
            for round in 0..<rounds {
                let f = rounds > 1 ? Double(round) / Double(rounds - 1) : 1
                let c = c0 * pow(c1 / c0, min(1, f * 1.35))
                var A = [Double](repeating: 0, count: offset[size]), g = [Double](repeating: 0, count: size)
                func add(_ idx: [Int], _ J: [Double], _ r: Double, _ weight: Double) {
                    for a in 0..<idx.count where J[a] != 0 {
                        let ja = J[a] * weight
                        g[idx[a]] -= ja * r
                        for b in 0..<idx.count where idx[b] <= idx[a] { A[offset[idx[a]] + idx[b] - low[idx[a]]] += ja * J[b] }
                    }
                }
                var idx = [Int](), J = [Double]()
                /// Effect of moving the control points P1 and P0 of an anchor on `n`, for its outgoing side.
                func outgoing(_ k: Int, _ n: Vec2, _ b0: Double, _ b1: Double) {
                    guard first[k] >= 0 else { return }
                    let K = knots[k], o = first[k]
                    idx.append(o); J.append(n.x * (b0 + b1)); idx.append(o + 1); J.append(n.y * (b0 + b1))
                    switch K.kind {
                    case .corner:
                        let at = o + 2 + (K.lockIn == nil ? 2 : 1)
                        if let l = K.lockOut { idx.append(at); J.append(n.dot(l) * b1) } else { idx.append(at); J.append(n.x * b1); idx.append(at + 1); J.append(n.y * b1) }
                    default:
                        idx.append(o + 3); J.append(n.dot(K.dir) * b1)
                        if K.kind == .free { idx.append(o + 4); J.append(n.dot(Vec2(-K.dir.y, K.dir.x)) * K.hout * b1) }
                    }
                }
                func incoming(_ k: Int, _ n: Vec2, _ b2: Double, _ b3: Double) {
                    guard first[k] >= 0 else { return }
                    let K = knots[k], o = first[k]
                    idx.append(o); J.append(n.x * (b2 + b3)); idx.append(o + 1); J.append(n.y * (b2 + b3))
                    switch K.kind {
                    case .corner:
                        if let l = K.lockIn { idx.append(o + 2); J.append(n.dot(l) * b2) } else { idx.append(o + 2); J.append(n.x * b2); idx.append(o + 3); J.append(n.y * b2) }
                    default:
                        idx.append(o + 2); J.append(-n.dot(K.dir) * b2)
                        if K.kind == .free { idx.append(o + 4); J.append(-n.dot(Vec2(-K.dir.y, K.dir.x)) * K.hin * b2) }
                    }
                }
                // The scan's say. Every sample of a segment pulls on the same few numbers, so they are gathered
                // per segment first and added to the whole at the end.
                var mass = [Double](repeating: 0, count: m)
                var parts = touched.map { Part(curve($0), $0, knots, first, m) }
                for i in touched { parts[place[i]].fill = i }
                q.withUnsafeBufferPointer { q in t.withUnsafeBufferPointer { t in w.withUnsafeBufferPointer { w in
                    give.withUnsafeBufferPointer { give in trust.withUnsafeBufferPointer { trust in seg.withUnsafeBufferPointer { seg in
                    parts.withUnsafeMutableBufferPointer { parts in place.withUnsafeBufferPointer { place in
                        withUnsafeTemporaryAllocation(of: Double.self, capacity: 8) { J in
                            for i in touched {
                                for k in samples(i) {
                                    let j = k >= n ? k - n : k
                                    let trusted = trust[j]
                                    guard trusted > 0, place[seg[j]] >= 0 else { continue }
                                    let part = place[seg[j]]
                                    let u = t[j], cu = parts[part].curve, v = cu.d1(u), l = v.length
                                    guard l > 1e-9 else { continue }
                                    let nx = -v.y / l, ny = v.x / l, d = cu.point(u) - q[j]
                                    let r = nx * d.x + ny * d.y
                                    let x = r / (max(0.45, c * w[j]) * give[j]), weight = trusted / (1 + x * x)
                                    let s = 1 - u, b0 = s * s * s, b1 = 3 * s * s * u, b2 = 3 * s * u * u, b3 = u * u * u
                                    parts[part].gather(nx, ny, b0 + b1, b1, b2, b2 + b3, r, weight, J)
                                }
                            }
                        }
                    } } } } } } } }
                for part in parts {
                    mass[part.fill] = part.count
                    for a in 0..<part.size {
                        let ia = part.idx[a]
                        g[ia] -= part.g[a]
                        for b in 0..<part.size where part.idx[b] <= ia { A[offset[ia] + part.idx[b] - low[ia]] += part.A[a * 8 + b] }
                    }
                }
                // Where the edge does not say how long a handle should be, it takes the length it has on a round arc.
                for i in touched {
                    let L = span(i), e = (i + 1) % m, h = 0.36 * L, lam = Self.handle * ease * max(4, mass[i])
                    idx.removeAll(keepingCapacity: true); J.removeAll(keepingCapacity: true)
                    let a = knots[i], b = knots[e]
                    let da = a.isSmooth ? a.dir : (a.lockOut ?? (a.vout.length > 1e-6 ? a.vout.normalized : (b.p - a.p).normalized))
                    if first[i] >= 0 {
                        let o = first[i]
                        if a.isSmooth { add([o + 3], [1], a.hout - h, lam) }
                        else {
                            let at = o + 2 + (a.lockIn == nil ? 2 : 1)
                            if a.lockOut != nil { add([at], [1], a.vout.dot(da) - h, lam) } else { add([at, at + 1], [da.x, da.y], a.vout.length - h, lam) }
                        }
                    }
                    if first[e] >= 0 {
                        let o = first[e]
                        if b.isSmooth { add([o + 2], [1], b.hin - h, lam) }
                        else {
                            let db = b.lockIn ?? (b.vin.length > 1e-6 ? b.vin.normalized : (a.p - b.p).normalized)
                            if b.lockIn != nil { add([o + 2], [1], b.vin.dot(db) - h, lam) } else { add([o + 2, o + 3], [db.x, db.y], b.vin.length - h, lam) }
                        }
                    }
                }
                // Curvature should run through a smooth anchor without a jump.
                if m > 1 {
                    for k in 0..<m where knots[k].isSmooth && first[k] >= 0 {
                        let K = knots[k], a = (k + m - 1) % m, e = (k + 1) % m
                        guard K.hin > 0.5, K.hout > 0.5 else { continue }
                        let P2 = knots[e].into, P1 = knots[a].out
                        let kout = 2 / 3 * K.dir.cross(P2 - K.p) / (K.hout * K.hout), kin = 2 / 3 * K.dir.cross(P1 - K.p) / (K.hin * K.hin)
                        let s = 0.36 * min(span(a), span(k)), unit = 0.5 * s * s
                        let raw = (kout - kin) * unit
                        guard abs(raw) < 3 else { continue }
                        let r = raw
                        let turnN = Vec2(-K.dir.y, K.dir.x)
                        let fo = unit * 2 / 3 / (K.hout * K.hout), fi = unit * 2 / 3 / (K.hin * K.hin)
                        idx.removeAll(keepingCapacity: true); J.removeAll(keepingCapacity: true)
                        incoming(e, turnN * fo, 1, 0)
                        outgoing(a, turnN * -fi, 0, 1)
                        let o = first[k]
                        idx.append(o); J.append(turnN.x * (fi - fo)); idx.append(o + 1); J.append(turnN.y * (fi - fo))
                        idx.append(o + 2); J.append(2 * kin * unit / K.hin); idx.append(o + 3); J.append(-2 * kout * unit / K.hout)
                        add(idx, J, r, ease * rules.flow * max(4, min(mass[a], mass[k])))
                    }
                }
                // Anchors stay near where the pen left them.
                for k in free {
                    let (d, hold) = drift(k)
                    add([first[k]], [1], d.x, hold.x); add([first[k] + 1], [1], d.y, hold.y)
                }
                now = cost(c, mass)
                let kept = knots
                save(touched)
                let A0 = A, g0 = g
                var taken = false, gain = 1.0
                for _ in 0..<5 {
                A = A0; g = g0
                for i in 0..<size { let d = offset[i + 1] - 1; A[d] += damp * A[d] + 1e-9 }
                guard Self.cholesky(&A, &g, low, offset, size) else { damp = max(damp * 10, 1e-2); continue }
                // Take the step, keeping handles pointing forwards.
                for k in free {
                    let o = first[k]
                    var K = knots[k]
                    let before = span(k), behind = span((k + m - 1) % m)
                    let cap = 0.12 * min(before, behind) + 1
                    var d = Vec2(g[o], g[o + 1])
                    if d.length > cap { d = d * (cap / d.length) }
                    K.p += d
                    if K.kind == .corner {
                        var at = o + 2
                        if let l = K.lockIn { K.vin = l * max(0.06 * behind, min(0.85 * behind, K.vin.dot(l) + g[at])); at += 1 }
                        else { K.vin += Vec2(g[at], g[at + 1]); at += 2; K.vin = Self.keep(Self.aim(K.vin, K.aimIn), behind) }
                        if let l = K.lockOut { K.vout = l * max(0.06 * before, min(0.85 * before, K.vout.dot(l) + g[at])) }
                        else { K.vout += Vec2(g[at], g[at + 1]); K.vout = Self.keep(Self.aim(K.vout, K.aimOut), before) }
                    } else {
                        let least = ease > 1 ? 0.15 : 0.06
                        K.hin = max(least * behind, min(0.85 * behind, K.hin + g[o + 2]))
                        K.hout = max(least * before, min(0.85 * before, K.hout + g[o + 3]))
                        if K.kind == .free { K.dir = K.dir.rotated(by: max(-0.3, min(0.3, g[o + 4]))).normalized }
                    }
                    knots[k] = K
                }
                    project(touched)
                    let then = cost(c, mass)
                    if then <= now * (1 + 1e-9) + 1e-9 { taken = true; gain = (now - then) / max(now, 1e-9); damp = max(1e-6, damp * 0.3); break }
                    knots = kept
                    recall(touched)
                    damp = max(damp * 8, 1e-4)
                }
                // Settled: nothing left to gain at the final setting.
                if c <= c1 * 1.0001, !taken || gain < 2e-4 { relocate(free); project(touched); break }
                // Anchors may have slid along the edge, so their place among the samples is read again.
                if round % 3 == 2 || round == rounds - 1 { relocate(free); project(touched) }
            }
        }

        /// How strongly an undecided handle takes its natural length, 
        static let handle = 0.0010

        /// Difference in curvature on the two sides of a smooth anchor, as a height in pixels.
        func jump(_ k: Int) -> Double {
            let m = knots.count, K = knots[k], a = (k + m - 1) % m, e = (k + 1) % m
            guard K.hin > 0.5, K.hout > 0.5 else { return 3 }
            let kout = 2 / 3 * K.dir.cross(knots[e].into - K.p) / (K.hout * K.hout), kin = 2 / 3 * K.dir.cross(knots[a].out - K.p) / (K.hin * K.hin)
            let s = 0.36 * min(span(a), span(k))
            return min(3, abs((kout - kin) * 0.5 * s * s))
        }
        /// How far an anchor has moved from its first place, and how strongly it is held there.
        func drift(_ k: Int) -> (Vec2, Vec2) {
            let K = knots[k], d = K.p - K.home, m = knots.count
            func hold(_ d: Double, _ reach: Double) -> Double { let over = abs(d) / max(reach, 1e-3); return over > 1 ? 4 * over : 0.05 }
            let slide = m > 1 ? 1 + 0.10 * min(span((k + m - 1) % m), span(k)) : 4
            switch K.kind {
            case .corner: let h = hold(d.length, K.reach); return (d, Vec2(h, h))
            // An extremum is known across the edge, and may only settle a little along it.
            case .upright: return (d, Vec2(hold(d.x, K.reach), hold(d.y, slide)))
            case .level: return (d, Vec2(hold(d.x, slide), hold(d.y, K.reach)))
            case .free: let h = hold(d.length, 2 * slide); return (d, Vec2(h, h))
            }
        }

        /// Turns a handle back until it is within reach of its aim.
        private static func aim(_ v: Vec2, _ aim: Vec2) -> Vec2 {
            guard aim.lengthSquared > 0.5, v.length > 1e-9 else { return v }
            let a = turnAngle(aim, v), most = 0.55
            return abs(a) <= most ? v : aim.rotated(by: a > 0 ? most : -most) * v.length
        }
        private static func keep(_ v: Vec2, _ span: Double) -> Vec2 {
            let l = v.length
            if l < 1e-9 { return v }
            return v * (max(0.06 * span, min(0.85 * span, l)) / l)
        }

        /// Finds each smooth anchor's place among the samples again after it has moved.
        func relocate(_ list: [Int]) {
            let m = knots.count
            for k in list where knots[k].isSmooth {
                let s = knots[k].sample
                let behind = m > 1 ? span((k + m - 1) % m) / step : Double(n) / 2, ahead = m > 1 ? span(k) / step : Double(n) / 2
                let lo = Int((s - 0.45 * behind).rounded(.up)), hi = Int((s + 0.45 * ahead).rounded(.down))
                guard hi > lo else { continue }
                var best = s, bestD = Double.infinity
                for i in lo...hi { let d = (q[wrap(i)] - knots[k].p).lengthSquared; if d < bestD { bestD = d; best = Double(i) } }
                knots[k].sample = best < 0 ? best + Double(n) : best >= Double(n) ? best - Double(n) : best
            }
            // Keep the walk around the outline in one direction from the first anchor.
            for i in 0..<m { for j in samples(i) { let x = wrap(j); if seg[x] != i { let near = abs(seg[x] - i) == 1 || abs(seg[x] - i) == m - 1; if !near { seg[x] = i; t[x] = 0.5 } } } }
        }

        /// Solves the banded system in place. Rows are stored from their first non-zero entry.
        private static func cholesky(_ A: inout [Double], _ g: inout [Double], _ low: [Int], _ off: [Int], _ n: Int) -> Bool {
            return A.withUnsafeMutableBufferPointer { a in g.withUnsafeMutableBufferPointer { b in
                for i in 0..<n {
                    let li = low[i], ri = off[i] - li
                    var j = li
                    while j < i {
                        let rj = off[j] - low[j]
                        var s = a[ri + j]
                        var k = max(li, low[j])
                        while k < j { s -= a[ri + k] * a[rj + k]; k += 1 }
                        a[ri + j] = s / a[rj + j]
                        j += 1
                    }
                    var d = a[ri + i], y = b[i]
                    var k = li
                    while k < i { d -= a[ri + k] * a[ri + k]; y -= a[ri + k] * b[k]; k += 1 }
                    if !(d > 1e-14) { return false }
                    a[ri + i] = d.squareRoot()
                    b[i] = y / a[ri + i]
                }
                for i in stride(from: n - 1, through: 0, by: -1) {
                    let li = low[i], ri = off[i] - li
                    b[i] /= a[ri + i]
                    let y = b[i]
                    var k = li
                    while k < i { b[k] -= a[ri + k] * y; k += 1 }
                }
                for i in 0..<n where !b[i].isFinite { return false }
                return true
            } }
        }

        // MARK: Judging the result

        struct Fault {
            var from: Int, to: Int, worst: Int
            var height: Double, excess: Double
            /// Short and shallow enough to be smoothed over unless the pen turned sharply there.
            var brief: Bool
        }

        /// The worst stretch along a segment where the curve leaves the scan for too long or by too much to call it a flaw.
        /// With `lasting`, short shallow stretches that could be flaws are passed over, so a long drift cannot hide behind one.
        func fault(_ i: Int, lasting: Bool = false) -> Fault? {
            var worst: Fault?
            var a: Int?, peak = 0.0, at = 0, rel = 0.0, sign = 0.0, quiet = 0
            let range = samples(i)
            func close(_ b: Int) {
                guard let s = a else { return }
                let j = wrap(at), length = Double(b - s + 1) * step / w[j]
                // A bump comes back to where the edge was heading. Where the edge ends up turned, a corner is being cut off.
                let arm = max(3, Int(0.3 * w[j] / step)), e = max(s, b)
                let into = q[wrap(s)] - q[wrap(s - arm)], out = q[wrap(e + arm)] - q[wrap(e)]
                let turned = abs(turnAngle(into, out)) > 0.7
                let long = length > rules.bumpLength * give[j], tall = peak > max(0.8, 0.5 * rules.bumpHeight * w[j] * (turned ? 0.6 : 1)) * give[j]
                if long || tall { let e = rel * (tall ? 1.5 : 1), brief = !long && peak < rules.bumpHeight * w[j]; if e > worst?.excess ?? 0, !(lasting && brief) { worst = Fault(from: s, to: b, worst: at, height: peak, excess: e, brief: brief) } }
                a = nil; peak = 0; rel = 0
            }
            for k in range {
                let j = wrap(k)
                let tol = self.tol[j], d = abs(dev[j])
                if trust[j] > 0, d > tol, sign == 0 || dev[j] * sign > 0 || a == nil {
                    if a == nil { a = k; sign = dev[j] }
                    if d > peak { peak = d; at = k }
                    rel = max(rel, d / tol); quiet = 0
                } else if a != nil {
                    quiet += 1
                    if Double(quiet) * step > 1.5 || dev[j] * sign < 0 { close(k - quiet); quiet = 0; sign = 0 }
                }
            }
            close(range.upperBound - quiet)
            return worst
        }
        /// Largest distance from the scan along a segment, compared with the tolerance there. Flaws count too.
        func peak(_ i: Int) -> Double {
            var x = 0.0
            for k in samples(i) { let j = wrap(k); if trust[j] > 0 { x = max(x, abs(dev[j]) / tol[j]) } }
            return x
        }
        struct TurnBack { var t: Double; var upright: Bool; var height: Double }
        /// Places inside a segment where the finished curve turns back, by at least `least` on both sides.
        func turnBacks(_ i: Int, least: Double) -> [TurnBack] {
            let c = curve(i), a = knots[i], b = knots[(i + 1) % knots.count]
            var out: [TurnBack] = []
            for upright in [true, false] {
                func v(_ t: Double) -> Double { let p = c.point(t); return upright ? p.x : p.y }
                let roots = c.extremumParameters(horizontal: upright)
                for (k, t) in roots.enumerated() {
                    // Up to the next turn, or the end of the curve. Past a smooth end the outline keeps going the same way.
                    func away(_ to: Double, _ end: Knot, last: Bool) -> Double {
                        let d = abs(v(to) - v(t))
                        return last && end.isSmooth && end.kind != (upright ? .upright : .level) ? d + 2 * least : d
                    }
                    let back = k > 0 ? away(roots[k - 1], a, last: false) : away(0, a, last: true)
                    let ahead = k + 1 < roots.count ? away(roots[k + 1], b, last: false) : away(1, b, last: true)
                    if min(back, ahead) >= least { out.append(TurnBack(t: t, upright: upright, height: min(back, ahead))) }
                }
            }
            return out.sorted { $0.t < $1.t }
        }
        func strain(_ list: [Int]) -> Double { list.reduce(0) { $0 + (fault($1)?.excess ?? 0) } }
    }
    // MARK: Structure

    struct Spot { var index: Int; var turn: Double; var home: Vec2; var reach: Double }

    /// The corners a lettering artist would draw: flaws taken out, worn ones carried on to a point.
    /// Clears `trust` wherever the scan is drawn over.
    static func corners(_ p: EdgeProfile, _ s: RefineSettings, _ r: Rules, pen: Double, w: [Double], give: [Double], trust: inout [Double]) -> [Spot] {
        let n = p.edge.count, h = p.step
        var list = EdgeRefiner.corners(p, settings: s)
        func wrap(_ i: Int) -> Int { ((i % n) + n) % n }
        func gap(_ a: Int, _ b: Int) -> Int { let d = b - a; return d >= 0 ? d : d + n }
        let sums = ArmSums(p.base)
        /// Blurred or worn stretch on either side of a corner, in samples.
        func zone(_ i: Int) -> Int { max(1, Int((max(1.3, min(0.13 * w[i], 0.09 * pen)) / h).rounded(.up))) }
        /// Line along the edge ending `z` samples before (or after) i, over an arm that stays clear of `room` samples.
        func side(_ i: Int, before: Bool, room: Int) -> (Vec2, Vec2)? {
            let z = zone(i), arm = min(Int(max(5, 0.4 * w[i]) / h), room - z - 1)
            guard arm >= 3 else { return nil }
            let a = wrap(before ? i - z - arm : i + z)
            return (p.base[wrap(before ? i - z : i + z)], sums.direction(a, a + arm))
        }

        // The tip of a hairline is one point, even where ink has rounded it so evenly that no corner shows.
        let reach = max(3, Int(max(4, 0.2 * pen) / h))
        if n > 8 * reach {
            var turn = [Double](repeating: 0, count: n)
            for i in 0..<n { turn[i] = turnAngle(sums.direction(wrap(i - 2 * reach), wrap(i - 2 * reach) + reach), sums.direction(wrap(i + reach), wrap(i + reach) + reach)) }
            var i = 0
            while i < n {
                let v = abs(turn[i])
                if v > 2.2, w[i] < 0.5 * pen || p.scale < 0.5 * pen {
                    var top = true
                    for k in 1...(2 * reach) where abs(turn[wrap(i + k)]) > v || abs(turn[wrap(i - k)]) >= v { top = false; break }
                    if top, !list.contains(where: { min(gap($0.index, i), gap(i, $0.index)) <= 2 * reach }) {
                        list.append(Corner(index: i, turn: turn[i], point: p.base[i]))
                    }
                }
                i += 1
            }
            list.sort { $0.index < $1.index }
        }

        // A dot is a diamond. Where ink has blunted one of its corners, the turn is still packed into a short stretch.
        let area = abs(Polygon.signedArea(p.base)), around = Double(n) * h
        if !p.isCounter, 4 * Double.pi * area / (around * around) > 0.42, Box(points: p.base).width < 2.9 * pen, Box(points: p.base).height < 2.9 * pen, list.count >= 2 {
            var grew = true
            while grew, list.count < 8 {
                grew = false
                for a in 0..<list.count {
                    let i = list[a].index, count = gap(i, list[(a + 1) % list.count].index), z = max(zone(i), Int(0.12 * p.scale / h))
                    let long = Double(count) * h
                    guard long > 0.7 * p.scale, count > 6 * z else { continue }
                    // Direction along the run, clear of the corners at its ends.
                    let arm = max(3, Int(0.16 * p.scale / h))
                    guard count > 2 * z + 4 * arm else { continue }
                    let spread = max(arm, Int(0.24 * p.scale / h))
                    let whole = turnAngle(sums.direction(wrap(i + z), wrap(i + z) + arm), sums.direction(wrap(i + count - z - arm), wrap(i + count - z - arm) + arm))
                    guard whole > 0.75 else { continue }
                    var best = 0.0, at = 0
                    for k in (z + arm + spread / 2)...max(z + arm + spread / 2, count - z - arm - spread / 2) where k + spread / 2 + arm < count {
                        let x = wrap(i + k - spread / 2 - arm), y = wrap(i + k + spread / 2)
                        let v = turnAngle(sums.direction(x, x + arm), sums.direction(y, y + arm))
                        if v > best { best = v; at = k }
                    }
                    guard best > 0.75, best > 0.58 * whole else { continue }
                    let j = wrap(i + at)
                    list.append(Corner(index: j, turn: best, point: p.base[j]))
                    list.sort { $0.index < $1.index }
                    grew = true
                    break
                }
            }
        }

        // Bumps and nicks: the edge leaves its line for a short way, not far, and then carries on as before.
        // They are drawn over, and any corners in them were never meant.
        struct Flaw { var from: Int; var count: Int; var score: Double }
        var flaws: [Flaw] = []
        // Distance along the edge. A tall blob is long to walk around, though its foot is short.
        let shares = [0.2, 0.3, 0.42, 0.55, 0.7, 0.88, 1.1, 1.35]
        for i in 0..<n where give[i] > 0.5 {
            let W = min(w[i], pen), arm = max(4, Int(max(4, 0.32 * W) / h))
            guard n > 8 * arm else { break }
            let before = sums.direction(wrap(i - arm), wrap(i - arm) + arm)
            // Only on an edge that was running steadily. The dip between two rounded strokes is part of the letter.
            guard abs(turnAngle(sums.direction(wrap(i - 2 * arm), wrap(i - 2 * arm) + arm), before)) < 0.24 else { continue }
            for share in shares {
                let count = Int(share * r.bumpLength * W * give[i] / h)
                guard count >= 3, count + 4 * arm < n / 2 else { continue }
                let j = wrap(i + count)
                let chord = p.base[j] - p.base[i], long = chord.length
                guard long > 0.3 * Double(count) * h, long < 0.72 * r.bumpLength * W else { continue }
                let d = chord * (1 / long)
                let t0 = turnAngle(before, d)
                guard abs(t0) < 0.45 else { continue }
                let after = sums.direction(j, j + arm)
                // On a bend, the line it leaves and rejoins is an arc that turns equally into and out of the chord.
                let t1 = turnAngle(d, after)
                guard abs(t1) < 0.45, abs(t0 - t1) < 0.26 else { continue }
                guard abs(turnAngle(after, sums.direction(wrap(j + arm), wrap(j + arm) + arm))) < 0.24 else { continue }
                let lean = 0.5 * (t0 + t1), side = max(1, count / 4)
                var up = 0.0, down = 0.0, early = 0.0, late = 0.0
                for k in 1..<count {
                    let v = p.base[wrap(i + k)] - p.base[i], along = max(0, min(long, v.dot(d)))
                    let x = v.cross(d) - lean * along * (long - along) / long
                    up = max(up, x); down = max(down, -x)
                    if k == side { early = x }
                    if k == count - side { late = x }
                }
                let tall = max(up, down)
                guard tall > max(1.1, 0.028 * W), tall < max(1.5, min(0.5 * W, 1.35 * r.bumpHeight * max(W, 0.85 * pen))) * give[i], tall > 0.11 * long,
                      // It starts and ends abruptly.
                      min(abs(early), abs(late)) > 0.4 * tall, early * late > 0 else { continue }
                flaws.append(Flaw(from: i, count: count, score: tall / (long + 0.15 * W)))
            }
        }
        for f in flaws.sorted(by: { $0.score > $1.score }) {
            guard (0...f.count).allSatisfy({ trust[wrap(f.from + $0)] > 0 }) else { continue }
            for k in 0...f.count { trust[wrap(f.from + k)] = 0 }
            let z = zone(f.from)
            list.removeAll { gap(wrap(f.from - z), $0.index) <= f.count + 2 * z }
        }

        // A weak turn on an otherwise calm edge was not meant as a corner.
        let weak = (22 + 70 * min(s.cornerRounding, 0.5)) * .pi / 180
        list.removeAll { c in abs(c.turn) < weak && give[c.index] > 0.6 }

        // Two turns the same way with a short bevel between them are one worn corner.
        var spots: [Spot] = []
        var used = Set<Int>()
        let count = list.count
        for a in 0..<count where !used.contains(a) {
            let b = (a + 1) % count
            guard count > 2, b != a, !used.contains(b), list[a].turn * list[b].turn > 0 else { continue }
            let i = list[a].index, j = list[b].index, len = gap(i, j), W = min(w[i], w[j])
            guard Double(len) * h < max(3, 0.34 * W) else { continue }
            let prev = list[(a + count - 1) % count].index, next = list[(b + 1) % count].index
            guard let A = side(i, before: true, room: gap(prev, i)), let B = side(j, before: false, room: gap(j, next)) else { continue }
            let den = A.1.cross(B.1)
            guard abs(den) > 0.3 else { continue }
            let x = A.0 + A.1 * ((B.0 - A.0).cross(B.1) / den)
            let mid = wrap(i + len / 2)
            guard x.distance(to: p.base[mid]) < (r.completion * W + 1.5) * give[mid], (x - A.0).dot(A.1) > -1, (B.0 - x).dot(B.1) > -1 else { continue }
            used.insert(a); used.insert(b)
            for k in 0...len { trust[wrap(i + k)] = 0 }
            spots.append(Spot(index: mid, turn: turnAngle(A.1, B.1), home: x, reach: 1 + 0.04 * W))
        }

        for a in 0..<count where !used.contains(a) {
            let c = list[a], i = c.index
            let prev = count > 1 ? list[(a + count - 1) % count].index : wrap(i - n / 2), next = count > 1 ? list[(a + 1) % count].index : wrap(i + n / 2)
            var spot = Spot(index: i, turn: c.turn, home: p.edge[i], reach: 0.6 + 0.02 * w[i])
            // Two corners facing each other across a pixel or two mark a join that must not be cut.
            let room = c.turn > 0 ? p.gap[i] : p.width[i]
            let tight = room < 3 || (0..<count).contains { $0 != a && p.edge[list[$0].index].distance(to: p.edge[i]) < 2.6 && Double(min(gap(i, list[$0].index), gap(list[$0].index, i))) * h > 5 }
            if tight { spot.reach = 0.3 }
            else if let A = side(i, before: true, room: gap(prev, i)), let B = side(i, before: false, room: gap(i, next)) {
                let den = A.1.cross(B.1)
                if abs(den) > 0.2 {
                    let x = A.0 + A.1 * ((B.0 - A.0).cross(B.1) / den)
                    let most = min((r.completion * w[i] + 1.5) * give[i], 0.35 * room)
                    if (x - A.0).dot(A.1) > -1, (B.0 - x).dot(B.1) > -1 {
                        let d = x - p.edge[i]
                        spot.home = d.length > most ? p.edge[i] + d.normalized * most : x
                        spot.reach = 0.8 + 0.03 * w[i]
                    }
                }
                // Both sides carry on in nearly the same direction: a snag on a bend, not a corner.
                let most = min(Double(gap(prev, i)), Double(gap(i, next))) * h
                if abs(turnAngle(A.1, B.1)) < 0.5, abs(c.turn) < 1.3, most > 1.4 * w[i], give[i] > 0.5 {
                    let z = zone(i)
                    for k in -z...z { trust[wrap(i + k)] = 0 }
                    continue
                }
                let z = zone(i)
                for k in -z...z { trust[wrap(i + k)] = 0 }
            }
            spots.append(spot)
        }
        return spots.sorted { $0.index < $1.index }
    }

    /// The smoothest line the hand could have meant: from corner to corner, curvature changes as little as it can
    /// while the line stays within a narrow band around the scan. Wavers, flat spots and elbows spread out and vanish.
    /// Anything that reaches out of the band is part of the letter and is followed.
    static func steadied(_ p: EdgeProfile, _ r: Rules, gap: [Double], corners: [Spot], trust: [Double], w: [Double], give: [Double], pen: Double) -> [Vec2] {
        let n = p.edge.count, h = p.step
        guard r.sweep > 0.001, n > 16 else { return p.base }
        let broad = w.map { max(min($0, pen), 0.55 * pen) }
        let room = (0..<n).map { min(max(0.5, min(r.sweep * broad[$0], 0.16 * w[$0])) * give[$0], max(0.2, 0.24 * gap[$0])) }
        var out = p.base
        let k = corners.count
        for c in 0..<max(1, k) {
            let from = k > 0 ? corners[c].index : 0
            var to = k > 0 ? corners[(c + 1) % k].index : n
            if k > 0, to <= from { to += n }
            let count = k > 0 ? to - from + 1 : n
            guard count >= 9 else { continue }
            let ids = (0..<count).map { (from + $0) % n }
            var q = ids.map { p.base[$0] }
            if k > 0 { q[0] = corners[c].home; q[count - 1] = corners[(c + 1) % k].home }
            // Tight bends are held less stiffly. They are measured inside the run, so that a corner at its end does not count.
            let long = Double(count) * h
            var bend = [Double](repeating: 1e-4, count: count)
            for i in 0..<count {
                let far = k > 0 ? min(i, count - 1 - i) : n / 4
                let a = min(max(3, Int(0.55 * broad[ids[i]] / h)), far)
                guard a >= 3 else { continue }
                func at(_ j: Int) -> Vec2 { q[k > 0 ? j : (j + count) % count] }
                bend[i] = max(1e-4, abs(turnAngle(at(i) - at(i - a), at(i + a) - at(i))) / (Double(a) * h))
            }
            if k > 0 {
                // Next to the ends the arms are too short to tell, so the closest sure reading is used.
                let sure = min(count / 2, max(3, Int(0.3 * broad[ids[0]] / h)))
                for i in 0..<sure { bend[i] = bend[sure]; bend[count - 1 - i] = bend[count - 1 - sure] }
            }
            bend = EdgeAnalyzer.runningMax(bend, radius: max(1, Int(p.scale * 0.12 / h)))
            var wv = (0..<count).map { max(6, min(r.stiffness * broad[ids[$0]] * give[ids[$0]], 4 / bend[$0], k > 0 ? max(5, long * 1.2) : .infinity)) }
            wv = EdgeAnalyzer.boxBlur(wv.map { log($0) }, radius: min((count - 1) / 2, max(1, Int(max(3, p.scale * 0.35) / h)))).map { exp($0) }
            let believed = ids.map { trust[$0] > 0 }
            var weight = believed.map { $0 ? 1.0 : 1e-4 }
            if k > 0 { weight[0] = 1e3; weight[count - 1] = 1e3 }
            var f = q
            for _ in 0..<18 {
                f = k > 0 ? Fairing.open(q, weights: weight, wavelength: wv, step: h) : Fairing.closed(q, weights: weight, wavelength: wv, step: h)
                for i in (k > 0 ? 1 : 0)..<(k > 0 ? count - 1 : count) where believed[i] {
                    let a = f[k > 0 ? i - 1 : (i - 1 + count) % count], b = f[k > 0 ? i + 1 : (i + 1) % count]
                    let d = abs((q[i] - f[i]).cross((b - a).normalized)) / room[ids[i]]
                    weight[i] = max(3, min(1e3, weight[i] * max(0.4, min(3, d * d))))
                }
            }
            for i in 0..<count where k == 0 || (i > 0 && i < count - 1) { out[ids[i]] = f[i] }
        }
        return out
    }

    /// Turning points of the edge once ripples are looked past, as places for level and upright anchors.
    static func extrema(_ p: EdgeProfile, _ line: [Vec2], _ r: Rules, corners: [Spot], trust: [Double], w: [Double], give: [Double], pen: Double) -> [Knot] {
        let n = p.edge.count, h = p.step
        let bend = EdgeAnalyzer.runningMax((0..<n).map { max(abs(p.turnLong[$0]) / p.armLong[$0], 1e-4) }, radius: max(1, Int(p.scale * 0.12 / h)))
        var wave = (0..<n).map { max(5, min(r.ripple * w[$0] * give[$0], 3.2 / bend[$0])) }
        wave = EdgeAnalyzer.boxBlur(wave.map { log($0) }, radius: max(1, Int(max(3, p.scale * 0.2) / h))).map { exp($0) }
        var out: [Knot] = []
        let k = corners.count
        for c in 0..<max(1, k) {
            let from = k > 0 ? corners[c].index : 0
            var to = k > 0 ? corners[(c + 1) % k].index : n
            if k > 0, to <= from { to += n }
            let count = k > 0 ? to - from + 1 : n
            guard count >= 9 else { continue }
            let ids = (0..<count).map { (from + $0) % n }
            var q = ids.map { line[$0] }
            if k > 0 { q[0] = corners[c].home; q[count - 1] = corners[(c + 1) % k].home }
            let wv = ids.map { k > 0 ? min(wave[$0], max(4, Double(count) * h * 0.8)) : wave[$0] }
            var weight = ids.map { max(trust[$0], 1e-5) }
            if k > 0 { weight[0] = 0.5; weight[count - 1] = 0.5 }
            var f = q
            for _ in 0..<5 {
                f = k > 0 ? Fairing.open(q, weights: weight, wavelength: wv, step: h) : Fairing.closed(q, weights: weight, wavelength: wv, step: h)
                for i in 0..<count where trust[ids[i]] > 0 {
                    let a = f[max(0, i - 1)], b = f[min(count - 1, i + 1)]
                    let d = (q[i] - f[i]).cross((b - a).normalized) / max(0.5, 0.03 * w[ids[i]])
                    weight[i] = 1 / ((1 + d * d) * (1 + d * d))
                }
            }
            if k == 0 { f.append(f[0]) }
            let g = CurveFitter.Guide(f, closed: k == 0, scale: p.scale)
            let unit = min(p.scale * 1.2, pen)
            for e in g.extrema(prominence: max(0.35, r.prominence * unit), spacing: max(2.5, 0.10 * unit)) {
                let i = ids[e.index % count]
                let upright = abs(e.tangent.y) > 0.5
                if k > 0 {
                    // Beside a corner, a slight turn-back belongs to the corner.
                    let start = g.len[e.index], end = g.len[g.len.count - 1] - start
                    func height(_ j: Int) -> Double { abs(upright ? f[j].x - f[e.index].x : f[j].y - f[e.index].y) }
                    if start < 0.45 * unit, height(0) < 0.06 * unit { continue }
                    if end < 0.45 * unit, height(count - 1) < 0.06 * unit { continue }
                }
                var knot = Knot(kind: upright ? .upright : .level, sample: Double(i), p: f[e.index], dir: e.tangent)
                knot.home = f[e.index]; knot.reach = 0.5 + 0.03 * w[i]
                out.append(knot)
            }
        }
        return out
    }

    // MARK: Whole path

    static func path(for source: EdgeProfile, settings s: RefineSettings, pen: Double, strokes: [DetailStroke], tips: Double) -> CurveFitter.Fitted {
        let p = abs(s.strokeThickness) > 1e-6 ? source.offset(by: s.strokeThickness / 2) : source
        let n = p.edge.count
        let rules = Rules(s)
        let w = p.width.map { max(4, min($0, pen * 1.3)) }
        var give = [Double](repeating: 1, count: n)
        for d in strokes {
            for i in 0..<n {
                let x = p.edge[i].distance(to: d.center) / max(d.radius, 1e-6)
                guard x < 1 else { continue }
                let f = d.strength * min(1, 2 * (1 - x))
                give[i] = f < 0 ? min(give[i], 1 + 0.85 * f) : max(give[i], 1 + 1.2 * f)
            }
        }
        // Hairlines and tight gaps are followed more closely, so strokes never thin out or touch.
        for i in 0..<n { give[i] *= max(0.35, min(1, 0.25 + p.gap[i] / 12)) }
        var trust = [Double](repeating: 1, count: n)
        let spots = corners(p, s, rules, pen: pen, w: w, give: give, trust: &trust)
        // The clearest reading of a gap is its narrowest one nearby.
        let gap = EdgeAnalyzer.runningMax(p.gap.map { -$0 }, radius: max(2, Int(0.2 * p.scale / p.step))).map { -$0 }
        let line = steadied(p, rules, gap: gap, corners: spots, trust: trust, w: w, give: give, pen: pen)
        let o = Outline(line, step: p.step, width: w, trust: trust, give: give, pen: pen, rules: rules)
        var knots = spots.map { c -> Knot in
            var k = Knot(kind: .corner, sample: Double(c.index), p: c.home)
            k.home = c.home; k.reach = c.reach; k.turn = c.turn
            return k
        }
        knots += extrema(p, line, rules, corners: spots, trust: trust, w: w, give: give, pen: pen)
        knots.sort { $0.sample < $1.sample }
        // An outline needs two anchors to stand on.
        while knots.count < 2 {
            let at = knots.isEmpty ? 0 : (Int(knots[0].sample) + n / 2) % n
            knots.append(free(line, at, n)); knots.sort { $0.sample < $1.sample }
        }
        o.knots = knots
        func rest(_ list: [Int]) {
            let m = o.knots.count
            for i in list {
                let L = o.span(i) * 0.36, e = (i + 1) % m, a = o.knots[i], b = o.knots[e]
                if a.isSmooth { o.knots[i].hout = L } else {
                    let g = max(1, min(Int(o.span(i) / p.step / 3), Int(max(3, 0.25 * w[Int(a.sample)]) / p.step)))
                    let z = min(g, max(1, Int(2 / p.step)))
                    o.knots[i].vout = (line[(Int(a.sample) + z + g) % n] - line[(Int(a.sample) + z) % n]).normalized * L
                    o.knots[i].aimOut = o.knots[i].vout.normalized
                }
                if b.isSmooth { o.knots[e].hin = L } else {
                    let g = max(1, min(Int(o.span(i) / p.step / 3), Int(max(3, 0.25 * w[Int(b.sample)]) / p.step)))
                    let z = min(g, max(1, Int(2 / p.step)))
                    o.knots[e].vin = (line[(Int(b.sample) - z - g + 2 * n) % n] - line[(Int(b.sample) - z + 2 * n) % n]).normalized * L
                    o.knots[e].aimIn = o.knots[e].vin.normalized
                }
            }
        }
        rest(Array(0..<o.knots.count)); o.assign(Array(0..<o.knots.count))
        let c1 = 0.7 * rules.tolerance
        o.solve(Array(0..<o.knots.count), rounds: 18, from: 0.6, to: c1)

        // Where one curve cannot follow the shape, the outline gets one more anchor there: a corner if the pen
        // turned on the spot, otherwise a smooth anchor.
        typealias State = ([Knot], [Int], [Double], [Double])
        func state() -> State { (o.knots, o.seg, o.t, o.dev) }
        func restore(_ s: State) { (o.knots, o.seg, o.t, o.dev) = s }
        /// Puts an anchor into segment i at a sample and refits its surroundings. Returns the strain left around it.
        func insert(_ i: Int, _ at: Int, corner: Bool, lasting: Bool) -> Double {
            let m = o.knots.count, pos = o.wrap(at)
            var K = free(line, pos, n)
            K.hin = 0.2 * o.span(i); K.hout = K.hin
            if corner {
                K.kind = .corner; K.turn = p.turnMid[pos]; K.home = p.edge[pos]; K.p = K.home
                K.reach = 1 + (0.5 * rules.completion + 0.02) * w[pos] * give[pos]
                let z = max(1, Int(max(1.3, min(0.14 * w[pos], 0.1 * pen)) / p.step))
                for k in -z...z { o.trust[o.wrap(pos + k)] = 0 }
            }
            let slot = i + 1
            o.knots.insert(K, at: slot)
            for j in 0..<n where o.seg[j] >= slot { o.seg[j] += 1 }
            let M = m + 1, e = (slot + M - 1) % M
            rest([e, slot]); o.assign([e, slot])
            o.solve(window(slot, 2, M), rounds: 10, from: 0.4, to: c1)
            // Judged by the worse half, so a stretch that needs two anchors can take them one at a time.
            let x = o.fault(e, lasting: lasting)?.excess ?? 0, y = o.fault(slot, lasting: lasting)?.excess ?? 0
            return max(x, y) + 0.2 * min(x, y)
        }
        // A stroke that wavers has pairs of slight turns along it. If one clean curve does as well, they go together.
        do {
            func gone(_ k: Int) -> Bool {
                let m = o.knots.count, e = (k + 1) % m, A = o.knots[k], B = o.knots[e]
                guard m > 4, A.kind == B.kind, A.kind == .upright || A.kind == .level else { return false }
                let high = A.kind == .upright ? abs(A.p.x - B.p.x) : abs(A.p.y - B.p.y), j = o.wrap(Int(A.sample))
                guard high < rules.waver * w[j] * give[j] else { return false }
                let before = state(), a = (k + m - 1) % m, whole = o.span(a) + o.span(k) + o.span(e)
                o.knots = o.knots.enumerated().filter { $0.offset != k && $0.offset != e }.map { $0.element }
                let M = m - 2, i = e < k ? k - 1 - 1 : (k == 0 ? M - 1 : k - 1), f = (i + 1) % M
                if o.knots[i].isSmooth { o.knots[i].hout = 0.36 * whole } else { o.knots[i].vout = o.knots[i].vout.normalized * (0.36 * whole) }
                if o.knots[f].isSmooth { o.knots[f].hin = 0.36 * whole } else { o.knots[f].vin = o.knots[f].vin.normalized * (0.36 * whole) }
                o.assign(Array(0..<M)); o.project(Array(0..<M))
                o.solve(window(i, 2, M), rounds: 9, from: 0.3, to: c1)
                let room = 1.15 + 0.5 * s.strokeStraightness
                if (o.fault(i)?.excess ?? 0) <= room, o.knots.count > 2 { return true }
                restore(before)
                return false
            }
            var k = 0
            while k < o.knots.count { if gone(k) { k = max(0, k - 2) } else { k += 1 } }
        }

        /// How far past the tolerance a stretch may go before it is worth an anchor of its own.
        let patience = rules.patience
        func mend() {
        var tried = Set<Int>()
        for _ in 0..<max(12, 2 * o.knots.count) {
            let m = o.knots.count
            var pick: (Int, Outline.Fault)?
            for i in 0..<m { for f in [o.fault(i), o.fault(i, lasting: true)].compactMap({ $0 }) where !tried.contains(o.wrap(f.worst)) && f.excess > max(patience, pick?.1.excess ?? 0) { pick = (i, f) } }
            guard let (i, f) = pick else { break }
            let first = Int(o.knots[i].sample), last = first + Int(o.span(i) / p.step)
            let edge = max(3, Int(2.5 / p.step))
            guard last - first > 2 * edge + 2 else { tried.insert(o.wrap(f.worst)); continue }
            let before = state(), trusted = o.trust
            let old = f.excess
            var spots: [(Int, Bool)] = []
            // The sharpest turn along the segment, if it is sharp enough and short enough to be meant.
            // Turns close to an anchor that is already a corner belong to that corner.
            var sharp = -1, most = 0.0
            func clear(_ k: Knot) -> Int { max(edge, k.isSmooth ? 0 : Int(1.5 * p.armMid[o.wrap(Int(k.sample))] / p.step)) }
            let from = first + clear(o.knots[i]), upTo = last - clear(o.knots[(i + 1) % m])
            if upTo > from { for k in from...upTo { let j = o.wrap(k), v = abs(p.turnMid[j]); if v > most, abs(p.turnShort[j]) > 0.5 * v { most = v; sharp = k } } }
            if most > (f.excess > 5 ? 0.7 : 1) * rules.cornerTurn { spots.append((sharp, true)) }
            let a = max(first + edge, min(last - edge, f.worst))
            spots.append((a, false))
            let far = max(first + edge, min(last - edge, a < (first + last) / 2 ? (a + last) / 2 : (a + first) / 2))
            if far != a { spots.append((far, false)) }
            if sharp >= 0, sharp != a { spots.append((sharp, false)) }
            // Anchors keep their distance from each other.
            let room = max(3, 0.10 * pen) / p.step
            spots = spots.compactMap { at, corner in
                let da = Double(at - first), db = Double(last - at)
                if da < room || db < room { return nil }
                // In-between anchors are a last resort.
                if !corner, f.excess < rules.reserve || f.brief { return nil }
                return (at, corner)
            }
            var best: (Double, State, [Double])?
            for (at, corner) in spots {
                restore(before); o.trust = trusted
                var left = insert(i, at, corner: corner, lasting: !f.brief) * (corner ? 0.8 : 1)
                // A round elbow must not become a corner: the pen has to have turned sharply, right there.
                if corner {
                    let K = o.knots[i + 1], j = o.wrap(at)
                    let turn = abs(p.turnMid[j]), focus = abs(p.turnShort[j]) / max(turn, 1e-6)
                    if !(turn > 1.1 && focus > 0.56 || turn > 0.6 && focus > 0.72) || abs(turnAngle(-K.vin, K.vout)) < 0.5 { left = .infinity }
                }
                if left < best?.0 ?? .infinity { best = (left, state(), o.trust) }
                if left <= 0, corner { break }
            }
            if let b = best, b.0 < 0.85 * old, b.0.isFinite { restore(b.1); o.trust = b.2 } else { restore(before); o.trust = trusted; tried.insert(o.wrap(f.worst)) }
        }
        }
        mend()
        // Every anchor has to earn its place. In-between ones are tried first, then those crowding a corner.
        /// Refits without anchor k and keeps the result if the shape survives.
        func drop(_ k: Int, allow: Double) -> Bool {
            let m = o.knots.count
            guard m > 2 else { return false }
            let before = state(), a = (k + m - 1) % m, e = (k + 1) % m
            let old = max(o.fault(a)?.excess ?? 0, o.fault(k)?.excess ?? 0), high = max(o.peak(a), o.peak(k))
            let ha = o.span(a), hk = o.span(k)
            let around = window(a, 3, m).map { o.fault($0)?.excess ?? 0 }.max() ?? 0
            o.knots.remove(at: k)
            for j in 0..<n where o.seg[j] >= k { o.seg[j] = o.seg[j] == 0 ? m - 2 : o.seg[j] - 1 }
            let M = m - 1, A = a > k ? a - 1 : a, B = e > k ? e - 1 : e
            // Handles start at the length they need to cover both stretches.
            let grow = (ha + hk) / max(ha, 1e-6), growB = (ha + hk) / max(hk, 1e-6)
            if o.knots[A].isSmooth { o.knots[A].hout *= min(grow, 3) } else { o.knots[A].vout = o.knots[A].vout * min(grow, 3) }
            if o.knots[B].isSmooth { o.knots[B].hin *= min(growB, 3) } else { o.knots[B].vin = o.knots[B].vin * min(growB, 3) }
            o.assign([A])
            o.solve(window(A, 2, M), rounds: 9, from: 0.3, to: c1)
            let left = o.fault(A), new = max(left.map { $0.brief ? min($0.excess, allow) : $0.excess } ?? 0, o.fault(A, lasting: true)?.excess ?? 0)
            let sides = window(A, 3, M).filter { $0 != A }.map { o.fault($0)?.excess ?? 0 }.max() ?? 0
            if new <= max(allow, old), sides <= max(allow, old, around), o.peak(A) <= max(high + 0.3, (left?.brief ?? true) ? 1.6 * allow : 1.2 * allow) { return true }
            restore(before)
            return false
        }
        for pass in 0..<2 {
            var k = 0
            while k < o.knots.count {
                if o.knots[k].kind == .free, drop(k, allow: rules.reserve) { continue }
                k += 1
            }
            guard pass == 0 else { break }
            k = 0
            while k < o.knots.count {
                let m = o.knots.count, K = o.knots[k]
                if !K.isSmooth, m > 3 {
                    // Two corners almost on top of each other are the tip of one stroke.
                    let b = o.knots[(k + 1) % m], a = o.knots[(k + m - 1) % m], close = max(3.5, 0.12 * pen)
                    if (!b.isSmooth && b.turn * K.turn > 0 && o.span(k) < close) || (!a.isSmooth && a.turn * K.turn > 0 && o.span((k + m - 1) % m) < close), drop(k, allow: 2.5 * patience) { continue }
                }
                if K.isSmooth, K.kind != .free, m > 3 {
                    let near = 0.4 * pen
                    let a = o.knots[(k + m - 1) % m], b = o.knots[(k + 1) % m]
                    let crowded = (!a.isSmooth && o.span((k + m - 1) % m) < near) || (!b.isSmooth && o.span(k) < near) || (a.kind == K.kind && o.span((k + m - 1) % m) < near) || (b.kind == K.kind && o.span(k) < near)
                    let tight = max(4, 0.13 * pen), beside = min(m > 0 ? o.span((k + m - 1) % m) : 0, o.span(k))
                    if crowded, drop(k, allow: beside < tight ? 3 * patience : beside < 2 * tight ? 1.7 * patience : patience) { continue }
                }
                k += 1
            }
        }
        // An in-between anchor that already runs almost level or upright is set exactly so, if the shape allows it.
        for k in o.knots.indices where o.knots[k].kind == .free {
            let d = o.knots[k].dir, m = o.knots.count
            guard min(abs(d.x), abs(d.y)) < 0.17 else { continue }
            let before = state(), sides = [(k + m - 1) % m, k]
            let old = sides.map { o.fault($0)?.excess ?? 0 }.max()!, high = sides.map { o.peak($0) }.max()!
            let level = abs(d.y) < abs(d.x)
            let area = window(k, 3, m), around = area.map { o.fault($0)?.excess ?? 0 }.max() ?? 0
            o.knots[k].kind = level ? .level : .upright
            o.knots[k].dir = level ? Vec2(d.x > 0 ? 1 : -1, 0) : Vec2(0, d.y > 0 ? 1 : -1)
            o.knots[k].home = o.knots[k].p; o.knots[k].reach = 1
            o.solve(window(k, 1, m), rounds: 7, from: c1, to: c1)
            if sides.contains(where: { (o.fault($0)?.excess ?? 0) > max(patience, old) || o.peak($0) > max(high, 1.3 * patience) }) || area.contains(where: { (o.fault($0)?.excess ?? 0) > max(patience, around) }) { restore(before) }
        }
        // Every place where the finished outline turns back carries an anchor.
        let least = max(0.4, 0.013 * pen)
        func worst(_ list: [Int]) -> Double { list.map { o.fault($0)?.excess ?? 0 }.max() ?? 0 }
        /// Sets a corner's handle exactly level or upright, so that a slight turn-back beside it goes into the corner itself.
        func lock(_ i: Int, _ turn: Outline.TurnBack) -> Bool {
            let m = o.knots.count, e = (i + 1) % m, L = o.span(i)
            let atStart = !o.knots[i].isSmooth && turn.t < 0.45, atEnd = !o.knots[e].isSmooth && turn.t > 0.55
            guard atStart || atEnd, turn.height < 0.09 * pen, (atStart ? turn.t : 1 - turn.t) * L < 0.7 * pen else { return false }
            let before = state(), area = window(i, 3, m), around = worst(area), k = atStart ? i : e
            let v = atStart ? o.knots[k].vout : o.knots[k].vin
            let axis = turn.upright ? Vec2(0, v.y > 0 ? 1 : -1) : Vec2(v.x > 0 ? 1 : -1, 0)
            guard abs(turnAngle(v, axis)) < 0.7 else { return false }
            if atStart { o.knots[k].lockOut = axis; o.knots[k].vout = axis * v.length } else { o.knots[k].lockIn = axis; o.knots[k].vin = axis * v.length }
            o.solve(window(i, 1, m), rounds: 8, from: 2 * c1, to: c1)
            if worst(area) <= max(1.4 * patience, around), o.turnBacks(i, least: least).count == 0 { return true }
            restore(before)
            return false
        }
        func mark(_ i: Int, _ turn: Outline.TurnBack) {
            let m = o.knots.count, c = o.curve(i), (x, y) = c.split(turn.t)
            // Its place on the scan: the closest sample of the segment.
            var best = Int(o.knots[i].sample) + 1, near = Double.infinity
            for k in o.samples(i) { let d = (line[o.wrap(k)] - x.p3).lengthSquared; if d < near { near = d; best = k } }
            let first = Int(o.knots[i].sample), last = first + Int(o.span(i) / p.step)
            best = max(first + 1, min(last - 1, best))
            var K = Knot(kind: turn.upright ? .upright : .level, sample: Double(o.wrap(best)), p: x.p3)
            let way = (y.c1 - x.c2)
            K.dir = turn.upright ? Vec2(0, way.y > 0 ? 1 : -1) : Vec2(way.x > 0 ? 1 : -1, 0)
            K.hin = x.c2.distance(to: x.p3); K.hout = y.c1.distance(to: x.p3); K.home = K.p; K.reach = 0.5 + 0.02 * w[o.wrap(best)]
            let e = (i + 1) % m
            if o.knots[i].isSmooth { o.knots[i].hout = x.c1.distance(to: x.p0) } else { o.knots[i].vout = x.c1 - x.p0 }
            if o.knots[e].isSmooth { o.knots[e].hin = y.c2.distance(to: y.p3) } else { o.knots[e].vin = y.c2 - y.p3 }
            o.knots.insert(K, at: i + 1)
            for j in 0..<n where o.seg[j] > i { o.seg[j] += 1 }
            o.assign([i, i + 1]); o.project([i, i + 1])
            // Settle it in, unless that disturbs anything. The division itself leaves the curve where it was.
            let exact = state(), area = window(i + 1, 3, m + 1), around = worst(area)
            o.solve(window(i + 1, 1, m + 1), rounds: 7, from: c1, to: c1)
            if worst(area) > max(patience, around) || !o.turnBacks(i, least: least).isEmpty || !o.turnBacks(i + 1, least: least).isEmpty { restore(exact) }
        }
        /// A level or upright anchor through which the outline simply carries on marks nothing.
        func demote() {
            let m = o.knots.count
            for k in 0..<m where o.knots[k].kind == .level || o.knots[k].kind == .upright {
                let across = o.knots[k].kind == .upright, a = o.curve((k + m - 1) % m).point(0.8), b = o.curve(k).point(0.2), q = o.knots[k].p
                if (across ? (a.x - q.x) * (b.x - q.x) : (a.y - q.y) * (b.y - q.y)) < 0 { o.knots[k].kind = .free }
            }
        }
        func markAll() {
            demote()
            for _ in 0..<4 {
                var i = 0, changed = false
                while i < o.knots.count {
                    if let turn = o.turnBacks(i, least: least).first, o.span(i) > 3 * p.step { changed = true; if !lock(i, turn) { mark(i, turn) } }
                    i += 1
                }
                if !changed { break }
            }
        }
        markAll()
        // With the extrema in place, some in-between anchors are no longer needed.
        func thin() {
        var j = 0
        while j < o.knots.count {
            if o.knots[j].kind == .free {
                // One that crowds its neighbour at a tip has to justify itself much harder.
                let before = state(), beside = min(o.span((j + o.knots.count - 1) % o.knots.count), o.span(j))
                if drop(j, allow: rules.reserve * (beside < 0.32 * pen ? 2.4 : 1)) {
                    if !o.turnBacks((j + o.knots.count - 1) % o.knots.count, least: least).isEmpty { restore(before) } else { continue }
                }
            }
            j += 1
        }
        }
        thin()
        // A corner whose two sides run on in nearly the same direction is not one.
        for k in o.knots.indices where o.knots[k].kind == .corner && o.knots.count > 2 {
            let K = o.knots[k], turn = turnAngle(-K.vin, K.vout), m = o.knots.count
            guard abs(turn) < 0.42 else { continue }
            let before = state(), area = window(k, 2, m), around = area.map { o.fault($0)?.excess ?? 0 }.max() ?? 0
            o.knots[k].kind = .free; o.knots[k].hin = K.vin.length; o.knots[k].hout = K.vout.length
            o.knots[k].dir = ((-K.vin).normalized + K.vout.normalized).normalized; o.knots[k].home = K.p
            o.solve(window(k, 1, m), rounds: 8, from: c1, to: c1)
            if area.contains(where: { (o.fault($0)?.excess ?? 0) > max(1.6 * patience, around) }) { restore(before) }
        }
        // One last pass over everything, kept only if it leaves no stretch worse off.
        let settled = state(), was = (0..<o.knots.count).map { o.fault($0)?.excess ?? 0 }.max() ?? 0
        o.solve(Array(0..<o.knots.count), rounds: 8, from: c1, to: c1)
        if ((0..<o.knots.count).map { o.fault($0)?.excess ?? 0 }.max() ?? 0) > max(patience, was) { restore(settled) }
        mend()
        markAll()
        thin()
        sweep(o, pen: pen, least: least, gap: gap)
        markAll()
        return finish(o, p, s, pen: pen, tips: tips)
    }

    /// Draws every stroke in one sweep. A hand that trembles leaves wavers, flat spots and elbows that are not part of
    /// the letter: wherever the outline runs more evenly without an anchor and still keeps to the stroke, the anchor goes.
    private static func sweep(_ o: Outline, pen: Double, least: Double, gap: [Double]) {
        let c = o.rules.sweep
        /// How far the outline may leave the scan at a sample.
        func room(_ j: Int) -> Double { min(0.35 * max(0.7, min(c * max(min(o.w[j], pen), 0.55 * pen), 0.17 * o.w[j])) * o.give[j], 0.2 + 0.12 * gap[j]) }
        /// The largest distance from the scan along a segment, in shares of what is allowed there.
        func strain(_ i: Int) -> Double {
            var x = 0.0
            for k in o.samples(i) { let j = o.wrap(k); if o.trust[j] > 0 { x = max(x, abs(o.dev[j]) / room(j)) } }
            return x
        }
        /// Evenness of the outline around a segment: the bending that is not shared out along it.
        typealias State = ([Knot], [Int], [Double], [Double])
        func state() -> State { (o.knots, o.seg, o.t, o.dev) }
        func restore(_ s: State) { (o.knots, o.seg, o.t, o.dev) = s }

        /// Refits without `count` anchors from k on. Keeps the result if the stroke still lies where it was written.
        func without(_ k: Int, _ count: Int, limit: Double) -> Bool {
            let m = o.knots.count
            guard m - count >= 2 else { return false }
            let before = state(), a = (k + m - 1) % m
            let gone = Set((0..<count).map { (k + $0) % m })
            let around = window(a, 2 + count, m).filter { i in !gone.contains(i) && i != a }.map(strain).max() ?? 0
            let whole = (0..<count).reduce(o.span(a)) { $0 + o.span((k + $1) % m) }
            let first = o.span(a), last = o.span((k + count - 1) % m)
            var map = [Int](repeating: 0, count: m), kept: [Knot] = []
            for i in 0..<m { if gone.contains(i) { map[i] = -1 } else { map[i] = kept.count; kept.append(o.knots[i]) } }
            let A = map[a], M = kept.count, E = (A + 1) % M
            let g0 = min(3, whole / max(first, 1e-6)), g1 = min(3, whole / max(last, 1e-6))
            if kept[A].isSmooth { kept[A].hout = min(0.6 * whole, kept[A].hout * g0) } else { kept[A].vout = kept[A].vout * g0 }
            if kept[E].isSmooth { kept[E].hin = min(0.6 * whole, kept[E].hin * g1) } else { kept[E].vin = kept[E].vin * g1 }
            for j in 0..<o.n { o.seg[j] = map[o.seg[j]] < 0 ? A : map[o.seg[j]] }
            o.knots = kept
            o.assign([A])
            o.solve(window(A, 1, M), rounds: 10, from: 1.5 * c, to: c)
            let area = window(A, 2, M).filter { $0 != A }.map(strain).max() ?? 0
            if strain(A) <= limit, area <= max(1, around), o.turnBacks(A, least: least).isEmpty { return true }
            restore(before)
            return false
        }
        o.ease = 6
        defer { o.ease = 1 }
        for _ in 0..<3 {
            let start = o.knots.count
            // Wavers first: two slight turns the same way, with or without an anchor between them.
            var k = 0
            while k < o.knots.count {
                let m = o.knots.count
                var done = false
                for count in [2, 3] where m > count + 2 {
                    let e = (k + count - 1) % m, A = o.knots[k], B = o.knots[e]
                    guard A.kind == B.kind, A.kind == .upright || A.kind == .level, count == 2 || o.knots[(k + 1) % m].kind == .free else { continue }
                    let high = A.kind == .upright ? abs(A.p.x - B.p.x) : abs(A.p.y - B.p.y), long = A.p.distance(to: B.p)
                    guard high < 2.2 * room(o.wrap(Int(A.sample))), high < 0.24 * long else { continue }
                    if without(k, count, limit: 1.15) { done = true; break }
                }
                if done { k = max(0, k - 3) } else { k += 1 }
            }
            // Then anchors that only follow a bend the hand did not mean.
            for count in [2, 1] {
                k = 0
                while k < o.knots.count {
                    let m = o.knots.count
                    // Close beside a corner, an anchor of its own only makes a hook.
                    let hook = count == 1 && m > 3 && ((!o.knots[(k + m - 1) % m].isSmooth && o.span((k + m - 1) % m) < 0.4 * pen) || (!o.knots[(k + 1) % m].isSmooth && o.span(k) < 0.4 * pen))
                    if m > count + 1, (0..<count).allSatisfy({ o.knots[(k + $0) % m].kind == .free }), without(k, count, limit: hook ? 3.5 : 1) { continue }
                    k += 1
                }
            }
            if o.knots.count == start { break }
        }
        // What is left is evened out: curvature should run through every anchor without a jolt.
        for _ in 0..<2 {
            for k in o.knots.indices where o.knots[k].isSmooth {
                let m = o.knots.count, before = state(), area = window(k, 2, m), around = area.map(strain).max() ?? 0, jolt = o.jump(k)
                let K = o.knots[k], stub = K.hin < 0.15 * o.span((k + m - 1) % m) || K.hout < 0.15 * o.span(k)
                guard jolt > 0.15 || stub else { continue }
                o.ease = 25
                o.solve(window(k, 1, m), rounds: 8, from: c, to: c)
                if (area.map(strain).max() ?? 0) > max(stub ? 2.4 : 1, around) || (o.jump(k) > jolt && !stub) { restore(before) }
            }
        }
    }

    private static func free(_ q: [Vec2], _ i: Int, _ n: Int) -> Knot {
        let g = max(2, min(8, n / 8))
        var k = Knot(kind: .free, sample: Double(i), p: q[i], dir: (q[(i + g) % n] - q[(i - g + n) % n]).normalized)
        k.home = q[i]
        return k
    }
    private static func window(_ i: Int, _ r: Int, _ m: Int) -> [Int] {
        2 * r + 1 >= m ? Array(0..<m) : (-r...r).map { ((i + $0) % m + m) % m }
    }

    private static func finish(_ o: Outline, _ p: EdgeProfile, _ s: RefineSettings, pen: Double, tips: Double) -> CurveFitter.Fitted {
        var nodes: [Node] = []
        for k in o.knots {
            var node = Node(point: k.p, handleIn: k.into, handleOut: k.out, kind: k.kind == .corner ? (abs(k.turn) > 1.75 ? .cusp : .corner) : .smooth)
            if k.isSmooth, abs(k.hin - k.hout) <= 0.02 * max(k.hin, k.hout) { node.kind = .symmetric }
            nodes.append(node)
        }
        // A side between two corners that hardly bows is a straight cut.
        let m = nodes.count
        for i in 0..<m {
            let j = (i + 1) % m
            guard m > 1, !nodes[i].kind.isSmooth, !nodes[j].kind.isSmooth else { continue }
            let a = nodes[i].point, b = nodes[j].point, l = a.distance(to: b)
            guard l > 0.5 else { nodes[i].handleOut = a; nodes[j].handleIn = b; continue }
            let c = Cubic(a, nodes[i].handleOut, nodes[j].handleIn, b), d = (b - a).normalized
            var bow = 0.0
            for k in 1..<12 { bow = max(bow, abs((c.point(Double(k) / 12) - a).cross(d))) }
            if bow < o.rules.straight * l, bow < 1.5 * o.tol[o.wrap(Int(o.knots[i].sample))] { nodes[i].handleOut = a; nodes[j].handleIn = b }
        }
        var fitted = CurveFitter.Fitted(path: BezierPath(nodes: nodes, isCounter: p.isCounter), nodeSample: o.knots.map { min(o.n - 1, max(0, Int($0.sample))) })
        CurveFitter.completeExtrema(&fitted, along: p.base, prominence: max(0.4, 0.013 * pen), near: max(2, 0.1 * pen), tolerance: 0.45)
        CurveFitter.gatherAnchors(&fitted, within: max(1.2, 0.055 * min(p.scale, pen)))
        CurveFitter.roundTips(&fitted, amount: tips, unit: min(p.scale, pen), scan: p.edge, keep: { o.give[o.wrap($0)] < 0.45 && p.gap[o.wrap($0)] > 4 }, extrema: true, least: max(0.4, 0.013 * pen))
        CurveFitter.completeExtrema(&fitted, along: p.base, prominence: max(0.4, 0.013 * pen), near: max(2, 0.1 * pen), tolerance: 0.3)
        for i in fitted.path.nodes.indices { fitted.path.nodes[i].inserted = fitted.path.extremum(at: i) != nil ? true : nil }
        return fitted
    }
}

extension EdgeProfile {
    /// The same edge moved outwards (or inwards, if negative), never so far that a stroke closes up or two touch.
    func offset(by amount: Double) -> EdgeProfile {
        let n = edge.count
        func moved(_ v: [Vec2]) -> [Vec2] {
            (0..<n).map { i in
                let out = -((base[(i + 1) % n] - base[(i - 1 + n) % n]).normalized.inwardNormal)
                return v[i] + out * (amount < 0 ? -min(-amount, 0.35 * width[i]) : min(amount, 0.4 * gap[i]))
            }
        }
        return EdgeProfile(contour: contour, isCounter: isCounter, step: step, edge: moved(edge), base: moved(base), width: width, gap: gap,
                           turnShort: turnShort, turnMid: turnMid, turnLong: turnLong, armMid: armMid, armLong: armLong, roughness: roughness, scale: scale)
    }
}
