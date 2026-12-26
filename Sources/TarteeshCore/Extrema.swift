import Foundation

/// The side of the shape an extremum sits on. y points down, so `top` is the smallest y.
public enum ExtremumSide: String, Codable, CaseIterable, Sendable { case left, right, top, bottom }

public extension Cubic {
    /// Parameters strictly inside the segment where the x derivative (or the y derivative) is zero and changes sign.
    func extremumParameters(horizontal: Bool) -> [Double] {
        let a0 = horizontal ? p0.x : p0.y, a1 = horizontal ? c1.x : c1.y, a2 = horizontal ? c2.x : c2.y, a3 = horizontal ? p3.x : p3.y
        // B'(t) / 3 = d0(1-t)² + 2 d1 t(1-t) + d2 t²  =  a t² + b t + c
        let d0 = a1 - a0, d1 = a2 - a1, d2 = a3 - a2
        let a = d0 - 2 * d1 + d2, b = 2 * (d1 - d0), c = d0
        var roots: [Double] = []
        let size = max(abs(d0), max(abs(d1), abs(d2)))
        guard size > 1e-12 else { return [] }
        if abs(a) < 1e-9 * size {
            if abs(b) > 1e-12 * size { roots = [-c / b] }
        } else {
            let disc = b * b - 4 * a * c
            // A double root touches zero without crossing it, so it is not an extremum.
            guard disc > 1e-14 * size * size else { return [] }
            let q = -0.5 * (b + (b < 0 ? -1 : 1) * disc.squareRoot())
            roots = [q / a]
            if abs(q) > 1e-15 * size { roots.append(c / q) }
        }
        return roots.filter { $0 > 1e-6 && $0 < 1 - 1e-6 }.sorted()
    }
}

public extension BezierPath {
    /// How far the outline must turn back on both sides before a point counts as an extremum.
    /// It keeps invisible ripples in a straight stem from collecting nodes.
    static let extremumProminence = 0.3

    /// If a smooth anchor sits exactly on an extremum, the side it marks.
    /// Corners, cusps and terminals are ends of strokes, not extrema of a curve, and return nil.
    func extremum(at i: Int) -> ExtremumSide? {
        let n = nodes.count
        guard n > 1, nodes[i].kind.isSmooth, nodes[i].hasHandleIn, nodes[i].hasHandleOut else { return nil }
        let node = nodes[i], p = node.point
        let before = segment((i + n - 1) % n), after = segment(i)
        func side(_ v: (Vec2) -> Double, _ low: ExtremumSide, _ high: ExtremumSide) -> ExtremumSide? {
            let reach = max(node.handleIn.distance(to: p), node.handleOut.distance(to: p))
            guard abs(v(node.handleIn) - v(p)) < 1e-4 * max(1, reach), abs(v(node.handleOut) - v(p)) < 1e-4 * max(1, reach) else { return nil }
            // Both neighbours must lie on the same side of the tangent, otherwise it is an inflection.
            let a = v(before.point(0.8)) - v(p), b = v(after.point(0.2)) - v(p)
            if a > 0 && b > 0 { return low }
            if a < 0 && b < 0 { return high }
            return nil
        }
        return side({ $0.x }, .left, .right) ?? side({ $0.y }, .top, .bottom)
    }

    var extremumCount: Int { nodes.indices.reduce(0) { $0 + (extremum(at: $1) == nil ? 0 : 1) } }

    /// Adds an anchor at every genuine extremum that has none.
    ///
    /// The position comes from the roots of the curve's derivative and the segment is divided there with
    /// De Casteljau's construction, so the outline does not move. At such a point the tangent is exactly
    /// horizontal or vertical, and the new handles are too.
    /// - Returns: the number of anchors added.
    @discardableResult
    mutating func insertExtrema(prominence: Double = BezierPath.extremumProminence) -> Int {
        guard nodes.count > 1 else { return 0 }
        struct Cut { var segment: Int; var t: Double; var horizontal: Bool }
        var cuts: [Cut] = []
        for i in 0..<nodes.count where !isLine(i) {
            let s = segment(i)
            for horizontal in [true, false] {
                for t in s.extremumParameters(horizontal: horizontal) where stands(i, t, horizontal, prominence) {
                    cuts.append(Cut(segment: i, t: t, horizontal: horizontal))
                }
            }
        }
        var added = 0
        // From the back, so earlier segment numbers stay valid.
        for (i, group) in Dictionary(grouping: cuts, by: { $0.segment }).sorted(by: { $0.key > $1.key }) {
            var from = 0.0, at = i
            for c in group.sorted(by: { $0.t < $1.t }) {
                let t = (c.t - from) / (1 - from)
                guard t > 1e-6, t < 1 - 1e-6 else { continue }
                // A smooth anchor a hair away already does the job.
                let p = segment(at).point(t)
                let near = [at, (at + 1) % nodes.count].contains { nodes[$0].kind.isSmooth && nodes[$0].point.distance(to: p) < 0.05 }
                if near { continue }
                at = insertNode(segment: at, t: t)
                // The derivative is zero here, so this only clears rounding in the last digits.
                if c.horizontal { nodes[at].handleIn.x = nodes[at].point.x; nodes[at].handleOut.x = nodes[at].point.x }
                else { nodes[at].handleIn.y = nodes[at].point.y; nodes[at].handleOut.y = nodes[at].point.y }
                let li = nodes[at].handleIn.distance(to: nodes[at].point), lo = nodes[at].handleOut.distance(to: nodes[at].point)
                nodes[at].kind = abs(li - lo) <= 0.02 * max(li, lo) ? .symmetric : .smooth
                nodes[at].inserted = true
                from = c.t; added += 1
            }
        }
        return added
    }

    /// Removes spare anchors that ended up beside an extremum, where the edge is almost flat and two anchors do one job.
    ///
    /// An anchor goes only if the outline stays within `tolerance` of where it was and no extremum is left without one.
    /// Corners, cusps and terminals are never touched.
    /// - Returns: the removed positions, each counted at the moment of its removal.
    @discardableResult
    mutating func tidyExtrema(near gap: Double, tolerance: Double = 0.12, prominence: Double = BezierPath.extremumProminence) -> [Int] {
        var removed: [Int] = []
        var i = 0
        while i < nodes.count, nodes.count > 3 {
            let n = nodes.count
            guard nodes[i].kind.isSmooth else { i += 1; continue }
            let marks = extremum(at: i) != nil
            let idle = nodes[i].inserted == true && !marks
            let crowded = !marks && [(i + n - 1) % n, (i + 1) % n].contains {
                nodes[$0].kind.isSmooth && nodes[$0].point.distance(to: nodes[i].point) < gap && (nodes[$0].inserted == true || extremum(at: $0) != nil)
            }
            if idle || crowded, let without = removing(i, tolerance: tolerance), without.extremumCount >= extremumCount {
                var probe = without
                if probe.insertExtrema(prominence: prominence) == 0 { self = without; removed.append(i); continue }
            }
            // It stays as an ordinary anchor, so it is not announced as an extremum node.
            if idle { nodes[i].inserted = nil }
            i += 1
        }
        return removed
    }

    /// The outline without one anchor, or nil if that would move it by more than `tolerance`.
    private func removing(_ i: Int, tolerance: Double) -> BezierPath? {
        let n = nodes.count, before = (i + n - 1) % n
        let old = [segment(before), segment(i)]
        var out = self
        out.removeNode(i)
        guard out.segment(i == 0 ? out.nodes.count - 1 : i - 1).drift(from: old) <= tolerance else { return nil }
        return out
    }

    /// Whether the outline really turns back at a point, by at least `prominence` on both sides
    /// before it reverses again or reaches a corner.
    private func stands(_ i: Int, _ t: Double, _ horizontal: Bool, _ prominence: Double) -> Bool {
        let n = nodes.count
        let q = segment(i).point(t), v0 = horizontal ? q.x : q.y
        func retreats(_ step: Int) -> Bool {
            var s = i, from = t, best = 0.0, sign = 0.0
            for _ in 0..<n {
                let c = segment(s), steps = 24
                for k in 1...steps {
                    let u = step > 0 ? from + (1 - from) * Double(k) / Double(steps) : from * (1 - Double(k) / Double(steps))
                    let p = c.point(u), d = (horizontal ? p.x : p.y) - v0
                    if sign == 0, abs(d) > 1e-9 { sign = d > 0 ? 1 : -1 }
                    if d * sign < best - 0.5 * prominence { return best >= prominence }
                    best = max(best, d * sign)
                    if best >= prominence { return true }
                }
                let next = step > 0 ? (s + 1) % n : s
                if !nodes[next].kind.isSmooth { return false }
                s = (s + step + n) % n
                from = step > 0 ? 0 : 1
            }
            return false
        }
        return retreats(1) && retreats(-1)
    }
}

extension CurveFitter.Guide {
    /// Samples at the genuine extrema of the refined edge, with the exact axis direction the curve has there.
    /// A turning point counts once the edge has come at least `prominence` away from it on both sides.
    func extrema(prominence: Double = BezierPath.extremumProminence, spacing: Double) -> [(index: Int, tangent: Vec2)] {
        let n = p.count
        guard n > 8 else { return [] }
        let m = closed ? n - 1 : n
        var found: [(index: Int, tangent: Vec2)] = []
        for horizontal in [true, false] {
            func v(_ i: Int) -> Double { let q = p[closed ? i % m : i]; return horizontal ? q.x : q.y }
            // Walk the edge and note every reversal larger than the threshold.
            var first = 0
            if closed { for i in 0..<m where v(i) > v(first) { first = i } }
            let last = closed ? first + m : m - 1
            var low = first, high = first, rising: Bool? = closed ? false : nil
            var pivots: [Int] = closed ? [first] : []
            for i in (first + 1)...last {
                if v(i) < v(low) { low = i }
                if v(i) > v(high) { high = i }
                switch rising {
                case nil:
                    // Until the edge has moved far enough one way, its start is still in question.
                    if v(i) - v(low) >= prominence { if low > first, v(first) - v(low) >= prominence { pivots.append(low) }; rising = true; high = i }
                    else if v(high) - v(i) >= prominence { if high > first, v(high) - v(first) >= prominence { pivots.append(high) }; rising = false; low = i }
                case true?: if v(high) - v(i) >= prominence { pivots.append(high); rising = false; low = i }
                case false?: if v(i) - v(low) >= prominence { pivots.append(low); rising = true; high = i }
                }
            }
            for k in pivots {
                // On a flat top the true turning point is the middle of the samples that share its height.
                var a = k, b = k
                let level = 0.004 + 0.02 * prominence
                while b - a < m / 4, closed || a > 1, abs(v(closed ? a - 1 + m : a - 1) - v(k)) < level { a -= 1 }
                while b - a < m / 4, closed || b < m - 2, abs(v(b + 1) - v(k)) < level { b += 1 }
                var i = (a + b) / 2
                if closed { i = ((i % m) + m) % m }
                let t = tangent[i]
                let along = horizontal ? t.y : t.x, across = horizontal ? t.x : t.y
                // Next to a corner the edge may turn back without ever running level. That is not an extremum of a curve.
                guard abs(across) < 0.3, abs(along) > 0.1 else { continue }
                if !closed, min(len[i], len[n - 1] - len[i]) < spacing { continue }
                found.append((i, horizontal ? Vec2(0, along > 0 ? 1 : -1) : Vec2(along > 0 ? 1 : -1, 0)))
            }
        }
        found.sort { $0.index < $1.index }
        // Two on nearly the same spot would only get in each other's way.
        var out: [(index: Int, tangent: Vec2)] = []
        for f in found where out.isEmpty || len[f.index] - len[out[out.count - 1].index] >= spacing { out.append(f) }
        if closed, out.count > 1, len[n - 1] - len[out[out.count - 1].index] + len[out[0].index] < spacing { out.removeLast() }
        return out
    }

    /// The same edge with exact tangents at the given samples.
    func holding(_ marks: [(index: Int, tangent: Vec2)]) -> CurveFitter.Guide {
        var t = tangent
        for m in marks { t[m.index] = m.tangent; if closed, m.index == 0 { t[t.count - 1] = m.tangent } }
        return CurveFitter.Guide(p: p, closed: closed, len: len, tangent: t, turned: turned, curvature: curvature)
    }
}
