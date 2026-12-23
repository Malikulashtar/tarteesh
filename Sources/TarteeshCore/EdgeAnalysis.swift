import Foundation

/// Everything the refiner needs to know about one edge, measured once per scan.
struct EdgeProfile {
    let contour: Int
    let isCounter: Bool
    /// Spacing between samples along the edge, in pixels.
    let step: Double
    /// The scanned edge, evenly resampled.
    let edge: [Vec2]
    /// The edge with only the pixel staircase taken off. Used for measuring, never for output.
    let base: [Vec2]
    /// Stroke thickness behind each sample.
    let width: [Double]
    /// Clear paper in front of each sample, up to the next stroke.
    let gap: [Double]
    /// Turn of the edge measured with short, medium and long arms.
    let turnShort: [Double]
    let turnMid: [Double]
    let turnLong: [Double]
    let armMid: [Double]
    let armLong: [Double]
    /// Local roughness: the typical height of ripples around each sample.
    let roughness: [Double]
    /// Characteristic stroke thickness of this contour.
    let scale: Double
}

enum EdgeAnalyzer {
    /// - Parameter pen: characteristic stroke width of the whole page.
    static func profile(_ c: RawContour, index: Int, field: InkField, level: Double, pen: Double) -> EdgeProfile {
        // Sample finely on hairlines and small marks, coarser on heavy strokes.
        let own = max(1.5, 2 * abs(c.area) / max(c.perimeter, 1))
        let scale = c.isCounter ? pen : min(own * 1.15, pen * 2.5)
        let wanted = max(0.4, min(1.6, scale / 22))
        let n = max(24, Int((c.perimeter / wanted).rounded()))
        let (edge, h) = resample(c.points, count: n)

        var ones = [Double](repeating: 1, count: n)
        let base = Fairing.closed(edge, weights: ones, wavelength: [Double](repeating: max(5, scale * 0.12), count: n), step: h)

        // Ray casts through the ink field.
        var width = [Double](repeating: 0, count: n), gap = width
        let reach = max(12, pen * 3)
        let every = max(1, Int((max(1, scale * 0.06) / h).rounded()))
        var probes: [(Double, Double)] = []
        let T = Float(level)
        field.ink.withUnsafeBufferPointer { buf in
            var i = 0
            while i < n {
                let k = max(1, min(n / 4, Int(2 / h)))
                let t = (base[(i + k) % n] - base[(i - k + n) % n]).normalized
                let inward = t.inwardNormal
                func cast(_ dir: Vec2, ink: Bool) -> Double {
                    var d = 1.25
                    while d < reach {
                        let v = field.sample(edge[i] + dir * d, buf)
                        if (v >= T) != ink { return d }
                        d += d < 12 ? 0.5 : 1
                    }
                    return reach
                }
                let w = min(cast(inward, ink: true), min(cast(inward.rotated(by: 0.45), ink: true), cast(inward.rotated(by: -0.45), ink: true)))
                let g = min(cast(-inward, ink: false), min(cast((-inward).rotated(by: 0.45), ink: false), cast((-inward).rotated(by: -0.45), ink: false)))
                probes.append((w, g))
                i += every
            }
        }
        let m = probes.count
        for i in 0..<n {
            let f = Double(i) / Double(every)
            let a = min(m - 1, Int(f)), b = (a + 1) % m, t = min(1, f - Double(a))
            width[i] = probes[a].0 + (probes[b].0 - probes[a].0) * t
            gap[i] = probes[a].1 + (probes[b].1 - probes[a].1) * t
        }
        width = boxBlur(width.map { min($0, pen * 2) }, radius: max(1, Int(scale * 0.15 / h)))

        // Turning at three arm lengths. A true corner turns the same at every length;
        // a round bend turns less as the arms get shorter.
        let sums = ArmSums(base)
        var t0 = [Double](repeating: 0, count: n), t1 = t0, t2 = t0, a1 = t0, a2 = t0
        for i in 0..<n {
            let w = min(width[i], pen * 1.4)
            let mid = max(4.5, 0.24 * w)
            a1[i] = mid
            a2[i] = mid * 2.2
            let limit = max(3, n / 5)
            t0[i] = sums.turn(i, max(3, min(limit, Int((mid * 0.5 / h).rounded()))))
            t1[i] = sums.turn(i, max(4, min(limit, Int((mid / h).rounded()))))
            t2[i] = sums.turn(i, max(5, min(limit, Int((a2[i] / h).rounded()))))
        }

        // Roughness: how far the edge strays from a broader fair curve, away from corners.
        for i in 0..<n where abs(t1[i]) > 0.6 { ones[i] = 1 }
        let broad = Fairing.closed(edge, weights: ones, wavelength: (0..<n).map { i in
            let r = a2[i] / max(abs(t2[i]), 0.02)
            return max(6, min(0.9 * width[i] + 4, 3.0 * r))
        }, step: h)
        var dev = [Double](repeating: 0, count: n), use = dev
        for i in 0..<n {
            let t = (broad[(i + 1) % n] - broad[(i - 1 + n) % n]).normalized
            let d = (edge[i] - broad[i]).cross(t)
            if abs(t1[i]) < 0.55 { dev[i] = d * d; use[i] = 1 }
        }
        let r = max(3, min(n, Int(max(12, scale * 1.2) / h)))
        let sd = boxBlur(dev, radius: r), su = boxBlur(use, radius: r)
        let rough = (0..<n).map { su[$0] > 0.05 ? (sd[$0] / su[$0]).squareRoot() : 0.2 }

        return EdgeProfile(contour: index, isCounter: c.isCounter, step: h, edge: edge, base: base, width: width, gap: gap,
                           turnShort: t0, turnMid: t1, turnLong: t2, armMid: a1, armLong: a2, roughness: rough, scale: scale)
    }

    static func resample(_ p: [Vec2], count: Int) -> ([Vec2], Double) {
        let n = p.count
        var cum = [Double](repeating: 0, count: n + 1)
        for i in 0..<n { cum[i + 1] = cum[i] + p[i].distance(to: p[(i + 1) % n]) }
        let total = cum[n], h = total / Double(count)
        var out: [Vec2] = []
        out.reserveCapacity(count)
        var j = 0
        for k in 0..<count {
            let s = Double(k) * h
            while j < n - 1 && cum[j + 1] < s { j += 1 }
            let l = cum[j + 1] - cum[j]
            out.append(Vec2.lerp(p[j], p[(j + 1) % n], l > 0 ? (s - cum[j]) / l : 0))
        }
        return (out, h)
    }

    static func boxBlur(_ v: [Double], radius: Int) -> [Double] {
        let n = v.count
        let r = min(radius, (n - 1) / 2)
        guard r > 0 else { return v }
        var s = 0.0
        for k in -r...r { s += v[(k + n) % n] }
        var out = v
        let d = Double(2 * r + 1)
        for i in 0..<n {
            out[i] = s / d
            s += v[(i + r + 1) % n] - v[(i - r + n) % n]
        }
        return out
    }
    static func runningMax(_ v: [Double], radius: Int) -> [Double] {
        let n = v.count
        let r = min(radius, (n - 1) / 2)
        guard r > 0 else { return v }
        // Two passes of block maxima (van Herk) on a wrapped copy.
        let m = n + 2 * r, k = 2 * r + 1
        var a = [Double](repeating: 0, count: m)
        for i in 0..<m { a[i] = v[((i - r) % n + n) % n] }
        var L = a, R = a
        for i in 1..<m where i % k != 0 { L[i] = max(L[i - 1], a[i]) }
        for i in stride(from: m - 2, through: 0, by: -1) where (i + 1) % k != 0 { R[i] = max(R[i + 1], a[i]) }
        return (0..<n).map { max(R[$0], L[min(m - 1, $0 + k - 1)]) }
    }
}

/// Prefix sums for least-squares line fits over any run of a closed edge, in constant time each.
struct ArmSums {
    let n: Int
    let o: Vec2
    let pts: [Vec2]
    var sx: [Double], sy: [Double], sxx: [Double], sxy: [Double], syy: [Double]
    init(_ p: [Vec2]) {
        n = p.count; pts = p; o = p[0]
        let z = [Double](repeating: 0, count: 2 * p.count + 1)
        sx = z; sy = z; sxx = z; sxy = z; syy = z
        for i in 0..<(2 * n) {
            let q = p[i % n] - o
            sx[i + 1] = sx[i] + q.x; sy[i + 1] = sy[i] + q.y
            sxx[i + 1] = sxx[i] + q.x * q.x; sxy[i + 1] = sxy[i] + q.x * q.y; syy[i + 1] = syy[i] + q.y * q.y
        }
    }
    /// Direction of the best line through samples a...b (b may run past n), oriented forwards.
    func direction(_ a: Int, _ b: Int) -> Vec2 {
        let c = Double(b - a + 1)
        let mx = (sx[b + 1] - sx[a]) / c, my = (sy[b + 1] - sy[a]) / c
        let xx = (sxx[b + 1] - sxx[a]) / c - mx * mx, yy = (syy[b + 1] - syy[a]) / c - my * my
        let xy = (sxy[b + 1] - sxy[a]) / c - mx * my
        let ang = 0.5 * atan2(2 * xy, xx - yy)
        let d = Vec2(cos(ang), sin(ang))
        let chord = pts[b % n] - pts[a % n]
        return d.dot(chord) < 0 ? -d : d
    }
    /// Signed turn of the edge at sample i, using arms of m samples.
    func turn(_ i: Int, _ m: Int) -> Double {
        let left = direction(((i - m) % n + n) % n, ((i - m) % n + n) % n + m)
        let right = direction(i, i + m)
        return turnAngle(left, right)
    }
}

// MARK: - Fairing solver

/// Finds the fairest curve near a set of points: it penalises change in curvature,
/// so circles, spirals and long pen sweeps pass through untouched while ripples
/// shorter than the given wavelength are removed. Unlike blurring, it does not shrink shapes.
enum Fairing {
    /// Closed curve with no fixed points.
    static func closed(_ q: [Vec2], weights: [Double], wavelength: [Double], step: Double) -> [Vec2] {
        let n = q.count
        let longest = wavelength.max() ?? 1
        let pad = min(4 * n, max(8, Int((3.2 * longest / step).rounded(.up))))
        let m = n + 2 * pad
        var ext = [Vec2](), w = [Double](), l = [Double]()
        ext.reserveCapacity(m); w.reserveCapacity(m); l.reserveCapacity(m)
        for i in 0..<m {
            let k = (((i - pad) % n) + n) % n
            ext.append(q[k]); w.append(weights[k]); l.append(wavelength[k])
        }
        let r = open(ext, weights: w, wavelength: l, step: step)
        return Array(r[pad..<(pad + n)])
    }

    /// Open run. Give an end point a large weight to pin it.
    static func open(_ q: [Vec2], weights: [Double], wavelength: [Double], step: Double) -> [Vec2] {
        let n = q.count
        guard n >= 5 else { return q }
        // Symmetric banded system, three off-diagonals, stored row by row.
        var d0 = [Double](repeating: 0, count: n), d1 = d0, d2 = d0, d3 = d0
        for i in 0..<n { d0[i] = weights[i] + 1e-9 }
        let k = 1 / (2 * Double.pi * step)
        for j in 0..<(n - 3) {
            let r = 0.5 * (wavelength[j + 1] + wavelength[j + 2]) * k
            let r2 = r * r
            let lam = r2 * r2 * r2
            // Row (-1, 3, -3, 1)
            d0[j] += lam; d0[j + 1] += 9 * lam; d0[j + 2] += 9 * lam; d0[j + 3] += lam
            d1[j] -= 3 * lam; d1[j + 1] -= 9 * lam; d1[j + 2] -= 3 * lam
            d2[j] += 3 * lam; d2[j + 1] += 3 * lam
            d3[j] -= lam
        }
        var x = [Double](repeating: 0, count: n), y = x
        // LDLᵀ in place: d0 becomes D, d1...d3 the sub-diagonals of L.
        for i in 0..<n {
            var a = d0[i]
            if i >= 1 { a -= d1[i - 1] * d1[i - 1] * d0[i - 1] }
            if i >= 2 { a -= d2[i - 2] * d2[i - 2] * d0[i - 2] }
            if i >= 3 { a -= d3[i - 3] * d3[i - 3] * d0[i - 3] }
            a = max(a, 1e-12)
            d0[i] = a
            if i + 1 < n {
                var b = d1[i]
                if i >= 1 { b -= d2[i - 1] * d1[i - 1] * d0[i - 1] }
                if i >= 2 { b -= d3[i - 2] * d2[i - 2] * d0[i - 2] }
                d1[i] = b / a
            }
            if i + 2 < n {
                var b = d2[i]
                if i >= 1 { b -= d3[i - 1] * d1[i - 1] * d0[i - 1] }
                d2[i] = b / a
            }
            if i + 3 < n { d3[i] = d3[i] / a }
        }
        // Solves for one right-hand side with the factors above.
        func solve(_ rx: inout [Double], _ ry: inout [Double]) {
            for i in 0..<n {
                if i >= 1 { rx[i] -= d1[i - 1] * rx[i - 1]; ry[i] -= d1[i - 1] * ry[i - 1] }
                if i >= 2 { rx[i] -= d2[i - 2] * rx[i - 2]; ry[i] -= d2[i - 2] * ry[i - 2] }
                if i >= 3 { rx[i] -= d3[i - 3] * rx[i - 3]; ry[i] -= d3[i - 3] * ry[i - 3] }
            }
            for i in 0..<n { rx[i] /= d0[i]; ry[i] /= d0[i] }
            for i in stride(from: n - 2, through: 0, by: -1) {
                rx[i] -= d1[i] * rx[i + 1]; ry[i] -= d1[i] * ry[i + 1]
                if i + 2 < n { rx[i] -= d2[i] * rx[i + 2]; ry[i] -= d2[i] * ry[i + 2] }
                if i + 3 < n { rx[i] -= d3[i] * rx[i + 3]; ry[i] -= d3[i] * ry[i + 3] }
            }
        }
        for i in 0..<n { let w = weights[i] + 1e-9; x[i] = w * q[i].x; y[i] = w * q[i].y }
        solve(&x, &y)
        // Smooth what the first pass left behind and add it back. Tight bends would otherwise be pulled
        // slightly inwards; this returns them to size, so counters and curves do not shrink.
        var ex = [Double](repeating: 0, count: n), ey = ex
        for i in 0..<n { let w = weights[i] + 1e-9; ex[i] = w * (q[i].x - x[i]); ey[i] = w * (q[i].y - y[i]) }
        solve(&ex, &ey)
        for i in 0..<n { x[i] += ex[i]; y[i] += ey[i] }
        var out = [Vec2]()
        out.reserveCapacity(n)
        for i in 0..<n { out.append(Vec2(x[i], y[i])) }
        return out
    }
}
