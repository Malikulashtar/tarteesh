import Foundation

/// A closed edge exactly as it appears in the scan, before any refinement.
public struct RawContour: Sendable {
    public var points: [Vec2]
    public var area: Double
    public var bounds: Box
    public var perimeter: Double
    public var isCounter: Bool { area < 0 }
    /// Strongest ink seen just inside the edge, used to tell faint stains from real marks.
    public var peakInk: Float = 1
}

/// Follows the ink edge between pixels by interpolating the scan's grey levels.
/// Ink always lies on the same side of the path, so outer edges have positive area and counters negative.
public enum ContourTracer {
    public static func trace(_ field: InkField, level: Double, token: CancelToken? = nil) throws -> [RawContour] {
        // A one-pixel border of paper closes strokes that touch the edge of the image.
        let w = field.width + 2, h = field.height + 2
        let T = Float(level)
        var g = [Float](repeating: 0, count: w * h)
        for y in 0..<field.height {
            g.replaceSubrange(((y + 1) * w + 1)..<((y + 1) * w + 1 + field.width), with: field.ink[(y * field.width)..<((y + 1) * field.width)])
        }
        var visited = [Bool](repeating: false, count: w * h)
        var out: [RawContour] = []

        try g.withUnsafeBufferPointer { v in
            try visited.withUnsafeMutableBufferPointer { seen in
                @inline(__always) func inside(_ x: Int, _ y: Int) -> Bool { v[y * w + x] >= T }
                @inline(__always) func cross(_ a: Float, _ b: Float) -> Double {
                    let d = b - a
                    return abs(d) < 1e-9 ? 0.5 : Double((T - a) / d)
                }
                for y in 1..<(h - 1) {
                    if y & 255 == 0 { try token?.check() }
                    for x in 0..<(w - 1) {
                        let a = inside(x, y), b = inside(x + 1, y)
                        if a == b || seen[y * w + x] { continue }
                        var pts: [Vec2] = []
                        // side: 0 top, 1 right, 2 bottom, 3 left — the side by which the cell is entered.
                        var cx = x, cy = a ? y : y - 1, side = a ? 0 : 2
                        var peak: Float = 0
                        repeat {
                            let tl = cy * w + cx
                            // Record the crossing on the side of entry.
                            switch side {
                            case 0:
                                seen[tl] = true
                                pts.append(Vec2(Double(cx) + cross(v[tl], v[tl + 1]) - 0.5, Double(cy) - 0.5))
                            case 2:
                                seen[tl + w] = true
                                pts.append(Vec2(Double(cx) + cross(v[tl + w], v[tl + w + 1]) - 0.5, Double(cy) + 0.5))
                            case 3:
                                pts.append(Vec2(Double(cx) - 0.5, Double(cy) + cross(v[tl], v[tl + w]) - 0.5))
                            default:
                                pts.append(Vec2(Double(cx) + 0.5, Double(cy) + cross(v[tl + 1], v[tl + w + 1]) - 0.5))
                            }
                            let A = v[tl] >= T, B = v[tl + 1] >= T, C = v[tl + w + 1] >= T, D = v[tl + w] >= T
                            peak = max(peak, max(max(v[tl], v[tl + 1]), max(v[tl + w], v[tl + w + 1])))
                            let crossTop = A != B, crossRight = B != C, crossBottom = C != D, crossLeft = D != A
                            var exit = -1
                            if crossTop && crossRight && crossBottom && crossLeft {
                                // Two diagonal ink corners. Join them only if the cell is mostly ink.
                                let mean = (v[tl] + v[tl + 1] + v[tl + w] + v[tl + w + 1]) / 4
                                var mid = mean >= T
                                if abs(mean - T) < 0.03 {
                                    // Two pixels touching at a corner. On a hairline that is the stroke itself, so keep it
                                    // whole. Between two solid strokes it is only a near miss, so keep them apart.
                                    var ink = 0, all = 0
                                    for yy in max(0, cy - 2)...min(h - 1, cy + 3) { for xx in max(0, cx - 2)...min(w - 1, cx + 3) {
                                        all += 1; if v[yy * w + xx] >= T { ink += 1 }
                                    } }
                                    mid = Double(ink) < 0.42 * Double(all)
                                }
                                let pairTR = (A && mid) || (B && !mid)
                                if pairTR { exit = [1, 0, 3, 2][side] } else { exit = [3, 2, 1, 0][side] }
                            } else {
                                if crossTop && side != 0 { exit = 0 }
                                else if crossRight && side != 1 { exit = 1 }
                                else if crossBottom && side != 2 { exit = 2 }
                                else { exit = 3 }
                            }
                            switch exit {
                            case 0: cy -= 1; side = 2
                            case 1: cx += 1; side = 3
                            case 2: cy += 1; side = 0
                            default: cx -= 1; side = 1
                            }
                        } while !(cx == x && ((side == 0 && cy == y && a) || (side == 2 && cy == y - 1 && !a)))
                        if pts.count < 3 { continue }
                        let area = Polygon.signedArea(pts)
                        out.append(RawContour(points: pts, area: area, bounds: Box(points: pts), perimeter: Polygon.perimeter(pts), peakInk: peak))
                    }
                }
            }
        }
        return out
    }
}
