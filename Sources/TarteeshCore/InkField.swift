import Foundation

/// Interleaved 8-bit RGBA pixels, not premultiplied, top row first.
public struct SourceImage: Sendable {
    public let width: Int
    public let height: Int
    public var rgba: [UInt8]
    public init(width: Int, height: Int, rgba: [UInt8]) {
        precondition(rgba.count == width * height * 4)
        self.width = width; self.height = height; self.rgba = rgba
    }
}

/// How much ink covers each pixel: 0 is bare paper, 1 is full ink.
/// The scan's own grey levels are kept, which is what lets the contour tracer
/// find the ink edge between pixels.
public struct InkField: Sendable {
    public let width: Int
    public let height: Int
    public var ink: [Float]
    /// Typical grain of the paper, on the same 0...1 scale.
    public var paperNoise: Double = 0
    public var inkColor = RGBA.black
    public var paperColor = RGBA.white
    public var darkInk = true

    public init(width: Int, height: Int, ink: [Float]) { self.width = width; self.height = height; self.ink = ink }

    /// Bilinear sample at a point in image space, where pixel (0,0) spans 0...1.
    @inline(__always) func sample(_ p: Vec2, _ buf: UnsafeBufferPointer<Float>) -> Float {
        let fx = p.x - 0.5, fy = p.y - 0.5
        let x0 = Int(fx.rounded(.down)), y0 = Int(fy.rounded(.down))
        let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
        @inline(__always) func at(_ x: Int, _ y: Int) -> Float {
            (x < 0 || y < 0 || x >= width || y >= height) ? 0 : buf[y * width + x]
        }
        let a = at(x0, y0) + (at(x0 + 1, y0) - at(x0, y0)) * tx
        let b = at(x0, y0 + 1) + (at(x0 + 1, y0 + 1) - at(x0, y0 + 1)) * tx
        return a + (b - a) * ty
    }
}

public enum InkFieldBuilder {

    public static func build(from image: SourceImage, settings: ScanSettings, token: CancelToken? = nil) throws -> InkField {
        let w = image.width, h = image.height, n = w * h
        let px = image.rgba

        // 1. Two-class split of the brightness, to find which side is paper.
        var hist = [Int](repeating: 0, count: 256)
        let step = max(1, n / 4_000_000)
        px.withUnsafeBufferPointer { p in
            var i = 0
            while i < n { hist[luma(p, i)] += 1; i += step }
        }
        let split = otsu(hist)
        let bright = hist[(split + 1)...].reduce(0, +), dark = hist[...split].reduce(0, +)
        let darkInk: Bool
        switch settings.polarity {
        case .automatic: darkInk = bright >= dark
        case .dark: darkInk = true
        case .light: darkInk = false
        }

        // 2. Representative paper and ink colours. The ink colour comes from the strongest ink only,
        //    so soft edges do not wash it out.
        let paper = meanColor(px, n, step) { darkInk ? $0 > split : $0 <= split }
        var strongest = split
        do {
            let total = darkInk ? dark : bright
            var acc = 0
            if darkInk {
                for v in 0...split { acc += hist[v]; if acc * 2 >= total { strongest = v; break } }
            } else {
                for v in stride(from: 255, to: split, by: -1) { acc += hist[v]; if acc * 2 >= total { strongest = v; break } }
            }
        }
        let inkC = meanColor(px, n, step) { darkInk ? $0 <= strongest : $0 >= strongest }

        // 3. Project every pixel on the paper → ink axis, so coloured inks work as well as black.
        var ax = inkC.0 - paper.0, ay = inkC.1 - paper.1, az = inkC.2 - paper.2
        let l2 = max(ax * ax + ay * ay + az * az, 1)
        ax /= l2; ay /= l2; az /= l2
        let axis = (ax, ay, az)
        var field = [Float](repeating: 0, count: n)
        try field.withUnsafeMutableBufferPointer { out in
            let o = UnsafeSendable(out)
            try px.withUnsafeBufferPointer { p in
                let s = UnsafeSendable(p)
                try parallelRows(h, token) { y in
                    for x in 0..<w {
                        let i = (y * w + x) * 4
                        let a = Double(s.v[i + 3]) / 255
                        // Transparent pixels count as paper.
                        let r = (Double(s.v[i]) - paper.0) * a, g = (Double(s.v[i + 1]) - paper.1) * a, b = (Double(s.v[i + 2]) - paper.2) * a
                        o.v[y * w + x] = Float(r * axis.0 + g * axis.1 + b * axis.2)
                    }
                }
            }
        }

        // 4. Even out lighting: subtract the local paper level, then rescale by the local ink level.
        if settings.evenLighting { try evenLighting(&field, w, h, token) }
        field.withUnsafeMutableBufferPointer { b in for i in 0..<n { b[i] = max(0, min(1, b[i])) } }

        var result = InkField(width: w, height: h, ink: field)
        result.paperNoise = paperNoise(field, step)
        result.darkInk = darkInk
        result.inkColor = RGBA(inkC.0 / 255, inkC.1 / 255, inkC.2 / 255)
        result.paperColor = RGBA(paper.0 / 255, paper.1 / 255, paper.2 / 255)

        // 5. Optional grain clean-up that leaves edges where they are.
        let passes = Int((settings.denoise * 12).rounded())
        if passes > 0 { try diffuse(&result, passes: passes, token) }
        return result
    }

    @inline(__always) private static func luma(_ p: UnsafeBufferPointer<UInt8>, _ i: Int) -> Int {
        let j = i * 4
        let a = Int(p[j + 3])
        let v = (Int(p[j]) * 54 + Int(p[j + 1]) * 183 + Int(p[j + 2]) * 19) >> 8
        return a == 255 ? v : (v * a + 255 * (255 - a)) / 255
    }

    private static func meanColor(_ px: [UInt8], _ n: Int, _ step: Int, where keep: (Int) -> Bool) -> (Double, Double, Double) {
        var r = 0.0, g = 0.0, b = 0.0, c = 0.0
        px.withUnsafeBufferPointer { p in
            var i = 0
            while i < n {
                if keep(luma(p, i)) {
                    let j = i * 4, a = Double(p[j + 3]) / 255
                    r += Double(p[j]) * a + 255 * (1 - a); g += Double(p[j + 1]) * a + 255 * (1 - a); b += Double(p[j + 2]) * a + 255 * (1 - a)
                    c += 1
                }
                i += step
            }
        }
        return c > 0 ? (r / c, g / c, b / c) : (0, 0, 0)
    }

    static func otsu(_ hist: [Int]) -> Int {
        let total = Double(hist.reduce(0, +))
        var sum = 0.0
        for i in 0..<hist.count { sum += Double(i) * Double(hist[i]) }
        var wB = 0.0, sB = 0.0, best = -1.0
        var lo = 127, hi = 127
        for t in 0..<hist.count {
            wB += Double(hist[t]); if wB == 0 { continue }
            let wF = total - wB; if wF == 0 { break }
            sB += Double(t) * Double(hist[t])
            let d = sB / wB - (sum - sB) / wF
            let v = wB * wF * d * d
            if v > best * (1 + 1e-12) { best = v; lo = t; hi = t } else if abs(v - best) <= best * 1e-9 { hi = t }
        }
        return (lo + hi) / 2
    }

    private static func evenLighting(_ f: inout [Float], _ w: Int, _ h: Int, _ token: CancelToken?) throws {
        let tile = max(24, min(160, max(w, h) / 24))
        let gw = (w + tile - 1) / tile, gh = (h + tile - 1) / tile
        guard gw > 1, gh > 1 else { return }
        var paper = [Float](repeating: .nan, count: gw * gh)
        var ink = [Float](repeating: .nan, count: gw * gh)
        f.withUnsafeBufferPointer { p in
            var bins = [Int](repeating: 0, count: 200)
            for gy in 0..<gh { for gx in 0..<gw {
                for i in 0..<200 { bins[i] = 0 }
                var c = 0
                for y in stride(from: gy * tile, to: min(h, (gy + 1) * tile), by: 2) {
                    for x in stride(from: gx * tile, to: min(w, (gx + 1) * tile), by: 2) {
                        let v = p[y * w + x]
                        bins[max(0, min(199, Int((v + 0.5) * 100)))] += 1; c += 1
                    }
                }
                func quantile(_ q: Double, _ range: Range<Int>) -> Float? {
                    let total = bins[range].reduce(0, +)
                    guard total > max(6, c / 60) else { return nil }
                    var acc = 0
                    for i in range { acc += bins[i]; if Double(acc) >= Double(total) * q { return Float(i) / 100 - 0.5 } }
                    return nil
                }
                // Paper is anything well below half ink; ink is anything well above.
                if let v = quantile(0.5, 0..<90) { paper[gy * gw + gx] = v }
                if let v = quantile(0.6, 105..<200) { ink[gy * gw + gx] = v }
            } }
        }
        fillGaps(&paper, gw, gh, fallback: 0)
        fillGaps(&ink, gw, gh, fallback: 1)
        for _ in 0..<2 { blurGrid(&paper, gw, gh); blurGrid(&ink, gw, gh) }
        // Nothing to correct on clean black-and-white scans.
        if paper.allSatisfy({ abs($0) < 0.02 }) && ink.allSatisfy({ abs($0 - 1) < 0.03 }) { return }
        let P = paper, K = ink
        try f.withUnsafeMutableBufferPointer { raw in
            let o = UnsafeSendable(raw)
            try parallelRows(h, token) { y in
                let gy = max(0, min(Float(gh - 1), (Float(y) + 0.5) / Float(tile) - 0.5))
                let y0 = min(gh - 2, Int(gy)), ty = gy - Float(y0)
                for x in 0..<w {
                    let gx = max(0, min(Float(gw - 1), (Float(x) + 0.5) / Float(tile) - 0.5))
                    let x0 = min(gw - 2, Int(gx)), tx = gx - Float(x0)
                    let i = y0 * gw + x0
                    @inline(__always) func s(_ g: [Float]) -> Float {
                        let a = g[i] + (g[i + 1] - g[i]) * tx, b = g[i + gw] + (g[i + gw + 1] - g[i + gw]) * tx
                        return a + (b - a) * ty
                    }
                    let lo = s(P), hi = max(lo + 0.35, min(1.3, s(K)))
                    o.v[y * w + x] = (o.v[y * w + x] - lo) / (hi - lo)
                }
            }
        }
    }

    private static func fillGaps(_ g: inout [Float], _ w: Int, _ h: Int, fallback: Float) {
        if g.allSatisfy({ $0.isNaN }) { g = [Float](repeating: fallback, count: g.count); return }
        while g.contains(where: { $0.isNaN }) {
            var n = g
            for y in 0..<h { for x in 0..<w where g[y * w + x].isNaN {
                var s: Float = 0, c: Float = 0
                for dy in -1...1 { for dx in -1...1 {
                    let a = x + dx, b = y + dy
                    if a >= 0, b >= 0, a < w, b < h, !g[b * w + a].isNaN { s += g[b * w + a]; c += 1 }
                } }
                if c > 0 { n[y * w + x] = s / c }
            } }
            g = n
        }
    }

    private static func blurGrid(_ g: inout [Float], _ w: Int, _ h: Int) {
        let s = g
        for y in 0..<h { for x in 0..<w {
            var a: Float = 0, c: Float = 0
            for dy in -1...1 { for dx in -1...1 {
                let p = x + dx, q = y + dy
                if p >= 0, q >= 0, p < w, q < h { let k: Float = (dx == 0 ? 2 : 1) * (dy == 0 ? 2 : 1); a += s[q * w + p] * k; c += k }
            } }
            g[y * w + x] = a / c
        } }
    }

    private static func paperNoise(_ f: [Float], _ step: Int) -> Double {
        var s = 0.0, c = 0.0
        var i = 0
        while i < f.count { let v = Double(f[i]); if v < 0.25 { s += v * v; c += 1 }; i += step }
        return c > 0 ? (s / c).squareRoot() : 0
    }

    /// Perona-Malik diffusion: smooths flat areas and stops at strong gradients, so edges do not move.
    private static func diffuse(_ f: inout InkField, passes: Int, _ token: CancelToken?) throws {
        let w = f.width, h = f.height
        let k2: Float = 0.12 * 0.12
        for _ in 0..<passes {
            let src = f.ink
            try f.ink.withUnsafeMutableBufferPointer { raw in
                let o = UnsafeSendable(raw)
                try src.withUnsafeBufferPointer { sp in
                    let s = UnsafeSendable(sp)
                    try parallelRows(h, token) { y in
                        let up = max(0, y - 1) * w, dn = min(h - 1, y + 1) * w, r = y * w
                        for x in 0..<w {
                            let c = s.v[r + x]
                            let a = s.v[up + x] - c, b = s.v[dn + x] - c, d = s.v[r + max(0, x - 1)] - c, e = s.v[r + min(w - 1, x + 1)] - c
                            let flow = a / (1 + a * a / k2) + b / (1 + b * b / k2) + d / (1 + d * d / k2) + e / (1 + e * e / k2)
                            o.v[r + x] = c + 0.2 * flow
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Parallel helpers

struct UnsafeSendable<T>: @unchecked Sendable { let v: T; init(_ v: T) { self.v = v } }

func parallelRows(_ rows: Int, _ token: CancelToken?, _ body: @Sendable (Int) -> Void) throws {
    let chunk = 64
    let chunks = (rows + chunk - 1) / chunk
    DispatchQueue.concurrentPerform(iterations: chunks) { c in
        if token?.isCancelled == true { return }
        for y in (c * chunk)..<min(rows, (c + 1) * chunk) { body(y) }
    }
    try token?.check()
}

/// Runs `body` for every index on all cores and collects the results in order.
func parallelMap<T>(_ count: Int, _ token: CancelToken?, progress: ((Double) -> Void)? = nil, _ body: @Sendable @escaping (Int) -> T) throws -> [T] {
    guard count > 0 else { return [] }
    var out = [T?](repeating: nil, count: count)
    let lock = NSLock()
    var done = 0
    out.withUnsafeMutableBufferPointer { raw in
        let o = UnsafeSendable(raw)
        let counter = UnsafeSendable(UnsafeMutablePointer<Int>.allocate(capacity: 1))
        counter.v.initialize(to: 0)
        let report = UnsafeSendable(progress)
        DispatchQueue.concurrentPerform(iterations: count) { i in
            if token?.isCancelled == true { return }
            o.v[i] = body(i)
            lock.lock()
            counter.v.pointee += 1
            let c = counter.v.pointee
            lock.unlock()
            if c % max(1, count / 40) == 0 { report.v?(Double(c) / Double(count)) }
        }
        done = counter.v.pointee
        counter.v.deallocate()
    }
    try token?.check()
    precondition(done == count)
    return out.map { $0! }
}

// MARK: - Exact-coverage rasterizer

/// Turns closed outlines back into ink coverage with exact anti-aliasing.
/// Used for imported SVG paths and for checking results against the scan.
public enum Rasterizer {
    public static func coverage(of polygons: [[Vec2]], width: Int, height: Int) -> [Float] {
        var acc = [Float](repeating: 0, count: (width + 2) * height + 4)
        let stride = width + 2
        acc.withUnsafeMutableBufferPointer { a in
            for poly in polygons where poly.count > 2 {
                var p = poly[poly.count - 1]
                for q in poly { line(a, stride, width, height, p, q); p = q }
            }
        }
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            var s: Float = 0
            for x in 0..<width { s += acc[y * stride + x]; out[y * width + x] = min(1, abs(s)) }
        }
        return out
    }

    private static func line(_ a: UnsafeMutableBufferPointer<Float>, _ stride: Int, _ w: Int, _ h: Int, _ p0: Vec2, _ p1: Vec2) {
        if p0.y == p1.y { return }
        let dir: Double = p0.y < p1.y ? 1 : -1
        let (u, v) = p0.y < p1.y ? (p0, p1) : (p1, p0)
        let dxdy = (v.x - u.x) / (v.y - u.y)
        var x = u.y < 0 ? u.x - u.y * dxdy : u.x
        let yStart = max(0, u.y)
        if yStart >= Double(h) || v.y <= 0 { return }
        let maxX = Double(w)
        for y in Int(yStart)..<min(h, Int(v.y.rounded(.up))) {
            let row = y * stride
            let dy = min(Double(y + 1), v.y) - max(Double(y), u.y)
            if dy <= 0 { continue }
            let xNext = x + dxdy * dy
            let d = dy * dir
            var (xa, xb) = x < xNext ? (x, xNext) : (xNext, x)
            xa = max(0, min(maxX, xa)); xb = max(0, min(maxX, xb))
            let x0f = xa.rounded(.down), x0i = Int(x0f)
            let x1c = xb.rounded(.up), x1i = Int(x1c)
            if x1i <= x0i + 1 {
                let xmf = 0.5 * (xa + xb) - x0f
                a[row + x0i] += Float(d - d * xmf)
                a[row + x0i + 1] += Float(d * xmf)
            } else {
                let s = 1 / (xb - xa)
                let x0 = xa - x0f
                let a0 = 0.5 * s * (1 - x0) * (1 - x0)
                let x1 = xb - x1c + 1
                let am = 0.5 * s * x1 * x1
                a[row + x0i] += Float(d * a0)
                if x1i == x0i + 2 {
                    a[row + x0i + 1] += Float(d * (1 - a0 - am))
                } else {
                    let a1 = s * (1.5 - x0)
                    a[row + x0i + 1] += Float(d * (a1 - a0))
                    for xi in (x0i + 2)..<(x1i - 1) { a[row + xi] += Float(d * s) }
                    let a2 = a1 + Double(x1i - x0i - 3) * s
                    a[row + x1i - 1] += Float(d * (1 - a2 - am))
                }
                a[row + x1i] += Float(d * am)
            }
            x = xNext
        }
    }
}
