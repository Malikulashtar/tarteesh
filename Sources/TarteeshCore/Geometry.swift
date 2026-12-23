import Foundation

// MARK: - Points and vectors

public struct Vec2: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = Vec2(0, 0)

    @inlinable public static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x + b.x, a.y + b.y) }
    @inlinable public static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(a.x - b.x, a.y - b.y) }
    @inlinable public static func * (a: Vec2, s: Double) -> Vec2 { Vec2(a.x * s, a.y * s) }
    @inlinable public static prefix func - (a: Vec2) -> Vec2 { Vec2(-a.x, -a.y) }
    @inlinable public static func += (a: inout Vec2, b: Vec2) { a.x += b.x; a.y += b.y }

    @inlinable public func dot(_ b: Vec2) -> Double { x * b.x + y * b.y }
    @inlinable public func cross(_ b: Vec2) -> Double { x * b.y - y * b.x }
    @inlinable public var lengthSquared: Double { x * x + y * y }
    @inlinable public var length: Double { (x * x + y * y).squareRoot() }
    @inlinable public func distance(to b: Vec2) -> Double { (self - b).length }
    @inlinable public var normalized: Vec2 {
        let l = length
        return l > 1e-12 ? Vec2(x / l, y / l) : .zero
    }
    /// The normal that points into the ink for contours traced by `ContourTracer`.
    @inlinable public var inwardNormal: Vec2 { Vec2(-y, x) }
    public func rotated(by angle: Double) -> Vec2 {
        let c = cos(angle), s = sin(angle)
        return Vec2(x * c - y * s, x * s + y * c)
    }
    public static func lerp(_ a: Vec2, _ b: Vec2, _ t: Double) -> Vec2 {
        Vec2(a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
    }

    // Stored as a compact [x, y] pair in project files.
    public init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        x = try c.decode(Double.self)
        y = try c.decode(Double.self)
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode((x * 10000).rounded() / 10000)
        try c.encode((y * 10000).rounded() / 10000)
    }
}

/// Signed angle that turns `a` onto `b`, in -π...π.
@inlinable public func turnAngle(_ a: Vec2, _ b: Vec2) -> Double { atan2(a.cross(b), a.dot(b)) }

public struct Box: Codable, Hashable, Sendable {
    public var minX: Double, minY: Double, maxX: Double, maxY: Double
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    public static let empty = Box(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
    public var isEmpty: Bool { minX > maxX || minY > maxY }
    public var width: Double { max(0, maxX - minX) }
    public var height: Double { max(0, maxY - minY) }
    public var center: Vec2 { Vec2((minX + maxX) / 2, (minY + maxY) / 2) }
    public mutating func add(_ p: Vec2) {
        minX = min(minX, p.x); minY = min(minY, p.y); maxX = max(maxX, p.x); maxY = max(maxY, p.y)
    }
    public mutating func add(_ b: Box) {
        minX = min(minX, b.minX); minY = min(minY, b.minY); maxX = max(maxX, b.maxX); maxY = max(maxY, b.maxY)
    }
    public func contains(_ p: Vec2) -> Bool { p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY }
    public func contains(_ b: Box) -> Bool { b.minX >= minX && b.maxX <= maxX && b.minY >= minY && b.maxY <= maxY }
    public func insetBy(_ d: Double) -> Box { Box(minX: minX + d, minY: minY + d, maxX: maxX - d, maxY: maxY - d) }
    public init<S: Sequence>(points: S) where S.Element == Vec2 {
        self = .empty
        for p in points { add(p) }
    }
}

// MARK: - Cubic segments

public struct Cubic: Hashable, Sendable {
    public var p0: Vec2, c1: Vec2, c2: Vec2, p3: Vec2
    public init(_ p0: Vec2, _ c1: Vec2, _ c2: Vec2, _ p3: Vec2) {
        self.p0 = p0; self.c1 = c1; self.c2 = c2; self.p3 = p3
    }
    @inlinable public func point(_ t: Double) -> Vec2 {
        let u = 1 - t
        let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
        return Vec2(a * p0.x + b * c1.x + c * c2.x + d * p3.x,
                    a * p0.y + b * c1.y + c * c2.y + d * p3.y)
    }
    @inlinable public func d1(_ t: Double) -> Vec2 {
        let u = 1 - t
        let a = 3 * u * u, b = 6 * u * t, c = 3 * t * t
        return (c1 - p0) * a + (c2 - c1) * b + (p3 - c2) * c
    }
    @inlinable public func d2(_ t: Double) -> Vec2 {
        let u = 1 - t
        return (c2 - c1 * 2 + p0) * (6 * u) + (p3 - c2 * 2 + c1) * (6 * t)
    }
    public func curvature(_ t: Double) -> Double {
        let a = d1(t), b = d2(t)
        let l = a.length
        return l > 1e-9 ? a.cross(b) / (l * l * l) : 0
    }
    public func split(_ t: Double) -> (Cubic, Cubic) {
        let a = Vec2.lerp(p0, c1, t), b = Vec2.lerp(c1, c2, t), c = Vec2.lerp(c2, p3, t)
        let d = Vec2.lerp(a, b, t), e = Vec2.lerp(b, c, t)
        let m = Vec2.lerp(d, e, t)
        return (Cubic(p0, a, d, m), Cubic(m, e, c, p3))
    }
    public var polygonLength: Double { p0.distance(to: c1) + c1.distance(to: c2) + c2.distance(to: p3) }

    /// Number of straight steps that keep the flattening error below `tolerance`.
    public func stepCount(tolerance: Double) -> Int {
        let a = (c2 - c1 * 2 + p0).length, b = (p3 - c2 * 2 + c1).length
        let m = max(a, b)
        let n = (0.75 * m / max(tolerance, 1e-6)).squareRoot().rounded(.up)
        return max(1, min(400, Int(n.isFinite ? n : 1)))
    }
    public func appendFlattened(to out: inout [Vec2], tolerance: Double) {
        let n = stepCount(tolerance: tolerance)
        if n > 1 { for i in 1..<n { out.append(point(Double(i) / Double(n))) } }
        out.append(p3)
    }
    /// Signed area swept by the segment (Green's theorem).
    public var areaTerm: Double {
        let a = 6 * p0.cross(c1) + 3 * p0.cross(c2) + p0.cross(p3)
        let b = 3 * c1.cross(c2) + 3 * c1.cross(p3) + 6 * c2.cross(p3)
        return (a + b) / 20
    }
    public func nearest(to q: Vec2) -> (t: Double, distance: Double) {
        var best = 0.0, bestD = Double.infinity
        let n = 24
        for i in 0...n {
            let t = Double(i) / Double(n)
            let d = (point(t) - q).lengthSquared
            if d < bestD { bestD = d; best = t }
        }
        var lo = max(0, best - 1 / Double(n)), hi = min(1, best + 1 / Double(n))
        for _ in 0..<30 {
            let m1 = lo + (hi - lo) / 3, m2 = hi - (hi - lo) / 3
            if (point(m1) - q).lengthSquared < (point(m2) - q).lengthSquared { hi = m2 } else { lo = m1 }
        }
        let t = (lo + hi) / 2
        return (t, (point(t) - q).length)
    }
}

public enum Polygon {
    /// Positive for outer contours, negative for counters, in the tracer's orientation.
    public static func signedArea(_ p: [Vec2]) -> Double {
        guard p.count > 2 else { return 0 }
        var s = 0.0
        let o = p[0]
        for i in 1..<(p.count - 1) { s += (p[i] - o).cross(p[i + 1] - o) }
        return s / 2
    }
    public static func perimeter(_ p: [Vec2]) -> Double {
        guard p.count > 1 else { return 0 }
        var s = p[p.count - 1].distance(to: p[0])
        for i in 1..<p.count { s += p[i].distance(to: p[i - 1]) }
        return s
    }
    public static func contains(_ poly: [Vec2], _ q: Vec2) -> Bool {
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > q.y) != (b.y > q.y), q.x < (b.x - a.x) * (q.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
    public static func distance(_ q: Vec2, _ a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let l2 = ab.lengthSquared
        guard l2 > 1e-18 else { return q.distance(to: a) }
        let t = max(0, min(1, (q - a).dot(ab) / l2))
        return q.distance(to: a + ab * t)
    }
}

// MARK: - Cancellation

public final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    public init() {}
    public func cancel() { lock.lock(); flag = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    public func check() throws { if isCancelled { throw TarteeshError.cancelled } }
}

public enum TarteeshError: Error, LocalizedError, Sendable {
    case cancelled
    case unreadable(String)
    case noInk
    public var errorDescription: String? {
        switch self {
        case .cancelled: return "Processing was cancelled."
        case .unreadable(let why): return why
        case .noInk: return "No ink was found. Try moving the ink threshold, or switch between dark and light ink."
        }
    }
}
