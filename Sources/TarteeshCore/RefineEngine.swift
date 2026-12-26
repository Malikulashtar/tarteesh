import Foundation

/// One piece of ink as found in the scan.
public struct SourceElement: Sendable {
    public let id: Int
    public let outer: Int
    public let counters: [Int]
    public let kind: ElementKind
    public let area: Double
    public let bounds: Box
}

/// The result of reading a scan. Changing refinement sliders reuses it.
public final class ScanAnalysis: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let contours: [RawContour]
    public let elements: [SourceElement]
    /// Isolated specks left out as scanning noise. They can be brought back by id.
    public let specks: [SourceElement]
    public let pinholes: [Int]
    /// Characteristic pen width in pixels.
    public let penWidth: Double
    public let inkColor: RGBA
    let profiles: [Int: EdgeProfile]
    let field: InkField
    let level: Double

    init(width: Int, height: Int, contours: [RawContour], elements: [SourceElement], specks: [SourceElement], pinholes: [Int],
         penWidth: Double, inkColor: RGBA, profiles: [Int: EdgeProfile], field: InkField, level: Double) {
        self.width = width; self.height = height; self.contours = contours; self.elements = elements; self.specks = specks
        self.pinholes = pinholes; self.penWidth = penWidth; self.inkColor = inkColor; self.profiles = profiles
        self.field = field; self.level = level
    }
    /// Edge points in the scan's own staircase, the "before" to compare anchors against.
    public var rawPointCount: Int { elements.reduce(0) { $0 + ([$1.outer] + $1.counters).reduce(0) { $0 + contours[$1].points.count } } }
}

/// What changed between the scan and the refined artwork, in source pixels.
public struct FidelityReport: Codable, Hashable, Sendable {
    public var maxShift = 0.0
    public var meanShift = 0.0
    /// 95 % of the edge moved less than this.
    public var typicalShift = 0.0
    /// Relative change in inked area.
    public var areaChange = 0.0
    public var penWidth = 0.0
    public var rawPoints = 0
    public var anchors = 0
    public var elements = 0
    public var counters = 0
    public var smallMarks = 0
    public var specksRemoved = 0
    public var pinholesFilled = 0
    public var symmetric = 0
    public var smooth = 0
    public var corners = 0
    public var cusps = 0
    /// Anchors that mark an extremum, and how many of them were added for it.
    public var extrema: Int?
    public var extremaAdded: Int?
    /// Anchors that shape rounded tips and do not sit on an extremum themselves.
    public var tips: Int?
    public init() {}
}

public struct RefinedElement: Sendable {
    public var element: Element
    /// Largest edge shift along each segment, per path. Drives the shift map.
    public var segmentShift: [[Double]]
}

public struct RefineResult: Sendable {
    public var elements: [RefinedElement]
    public var report: FidelityReport
}

public enum RefineEngine {

    // MARK: Reading the scan

    public static func analyse(_ full: InkField, settings: ScanSettings, region: Box? = nil, token: CancelToken? = nil,
                               progress: ((Double) -> Void)? = nil) throws -> ScanAnalysis {
        var field = full
        var origin = Vec2.zero
        if let r = region {
            let x0 = max(0, Int(r.minX.rounded(.down))), y0 = max(0, Int(r.minY.rounded(.down)))
            let x1 = min(full.width, Int(r.maxX.rounded(.up))), y1 = min(full.height, Int(r.maxY.rounded(.up)))
            if x1 - x0 > 4, y1 - y0 > 4 {
                var ink = [Float](); ink.reserveCapacity((x1 - x0) * (y1 - y0))
                for y in y0..<y1 { ink.append(contentsOf: full.ink[(y * full.width + x0)..<(y * full.width + x1)]) }
                field = InkField(width: x1 - x0, height: y1 - y0, ink: ink)
                field.paperNoise = full.paperNoise; field.inkColor = full.inkColor
                origin = Vec2(Double(x0), Double(y0))
            }
        }
        var contours = try ContourTracer.trace(field, level: settings.threshold, token: token)
        progress?(0.25)

        // Pen width: 2 × area ÷ perimeter is the thickness of a stroke of any length. Taken from the finer
        // scripts on the page so that small writing next to large is not mistaken for noise.
        let outers = contours.indices.filter { !contours[$0].isCounter && contours[$0].area > 0.75 }
        let sized = outers.filter { contours[$0].area > 12 }
        func weightedWidth(_ q: Double, of set: [Int]) -> Double {
            let list = set.map { (2 * contours[$0].area / contours[$0].perimeter, contours[$0].area) }.sorted { $0.0 < $1.0 }
            let total = list.reduce(0) { $0 + $1.1 }
            var acc = 0.0
            for (w, a) in list { acc += a; if acc >= total * q { return w } }
            return list.last?.0 ?? 4
        }
        // 2A/P understates strokes that taper, so it is scaled up slightly.
        let pen = max(2, weightedWidth(0.5, of: sized) * 1.25)
        // Dust is left out of the estimate, or a dirty page would lower the bar for itself.
        let clean = sized.filter { contours[$0].area > 0.16 * pen * pen }
        let fine = clean.isEmpty ? pen : max(2, min(pen, weightedWidth(0.12, of: clean) * 1.25))

        let amount = settings.noiseRemoval
        let speckArea = amount <= 0 ? 0 : max(2.5, pow(fine * 0.75 * amount, 2))
        let holeArea = amount <= 0 ? 0 : max(2.5, pow(fine * 0.5 * amount, 2))

        // Counters belong to the smallest piece of ink around them.
        let bySize = sized.sorted { contours[$0].area < contours[$1].area }
        var holes: [Int: [Int]] = [:], pinholes: [Int] = []
        for i in contours.indices where contours[i].isCounter {
            if abs(contours[i].area) < holeArea { pinholes.append(i); continue }
            let b = contours[i].bounds
            if let o = bySize.first(where: { contours[$0].bounds.contains(b) && Polygon.contains(contours[$0].points, contours[i].points[0]) }) {
                holes[o, default: []].append(i)
            }
        }
        try token?.check()

        var elements: [SourceElement] = [], specks: [SourceElement] = []
        for o in outers {
            let c = contours[o]
            let h = holes[o] ?? []
            let roundness = 4 * Double.pi * c.area / max(1, c.perimeter * c.perimeter)
            let size = max(c.bounds.width, c.bounds.height)
            let kind: ElementKind = h.isEmpty && roundness > 0.5 && size < pen * 2.6 ? .dot : (size < pen * 6.5 && c.area < 9 * pen * pen ? .mark : .letterform)
            let e = SourceElement(id: o, outer: o, counters: h, kind: kind, area: c.area, bounds: c.bounds)
            // Faint stains reach the threshold but never look like ink.
            let faint = Double(c.peakInk) < settings.threshold + 0.12 && c.area < speckArea * 5
            if c.area < speckArea || faint { specks.append(e) } else { elements.append(e) }
        }
        guard !elements.isEmpty || !specks.isEmpty else { throw TarteeshError.noInk }

        let wanted = elements.flatMap { [$0.outer] + $0.counters } + specks.map { $0.outer }
        let snapshot = contours, f = field, level = settings.threshold
        let list = try parallelMap(wanted.count, token, progress: { progress?(0.3 + 0.7 * $0) }) { i in
            EdgeAnalyzer.profile(snapshot[wanted[i]], index: wanted[i], field: f, level: level, pen: pen)
        }
        var profiles: [Int: EdgeProfile] = [:]
        for p in list { profiles[p.contour] = p }

        if origin != .zero {
            for i in contours.indices {
                for k in contours[i].points.indices { contours[i].points[k] += origin }
                let b = contours[i].bounds
                contours[i].bounds = Box(minX: b.minX + origin.x, minY: b.minY + origin.y, maxX: b.maxX + origin.x, maxY: b.maxY + origin.y)
            }
            for (k, p) in profiles { profiles[k] = p.moved(by: origin) }
            func shift(_ e: SourceElement) -> SourceElement {
                SourceElement(id: e.id, outer: e.outer, counters: e.counters, kind: e.kind, area: e.area, bounds: contours[e.outer].bounds)
            }
            elements = elements.map(shift); specks = specks.map(shift)
        }
        progress?(1)
        return ScanAnalysis(width: full.width, height: full.height, contours: contours, elements: elements, specks: specks, pinholes: pinholes,
                            penWidth: pen, inkColor: full.inkColor, profiles: profiles, field: field, level: settings.threshold)
    }

    // MARK: Refining

    public static func refine(_ scan: ScanAnalysis, settings: RefineSettings, strokes: [DetailStroke] = [], restored: Set<Int> = [],
                              extremaOnly: Set<Int>? = nil, token: CancelToken? = nil, progress: ((Double) -> Void)? = nil) throws -> RefineResult {
        let source = (scan.elements + scan.specks.filter { restored.contains($0.id) }).sorted { $0.id < $1.id }
        struct Job { var element: Int; var contour: Int }
        var jobs: [Job] = []
        for (i, e) in source.enumerated() { for c in [e.outer] + e.counters { jobs.append(Job(element: i, contour: c)) } }
        struct Done { var path: BezierPath; var shift: [Double]; var sum: Double; var count: Int; var bins: [Int]; var area: Double }
        let list = jobs, dots = source.map { $0.kind == .dot }, ids = source.map { $0.id }
        let results = try parallelMap(jobs.count, token, progress: progress) { j -> Done in
            let p = scan.profiles[list[j].contour]!
            let near = strokes.filter { d in
                let b = scan.contours[list[j].contour].bounds
                return b.insetBy(-d.radius).contains(d.center)
            }
            var own = settings
            if let only = extremaOnly, !only.contains(ids[list[j].element]) { own.addExtrema = false }
            // A dot is one press of the pen: its corners are always meant, even where ink has softened them.
            if dots[list[j].element] { own.cornerSensitivity = min(1, own.cornerSensitivity + 0.15); own.cornerRounding = 0 }
            let tips = settings.tipRounding
            let fitted: CurveFitter.Fitted
            if own.addExtrema {
                fitted = MasterFitter.path(for: p, settings: own, pen: scan.penWidth, strokes: near, tips: tips)
            } else {
                let edge = EdgeRefiner.refine(p, settings: own, pen: scan.penWidth, strokes: near)
                fitted = CurveFitter.path(for: edge, sampleCount: p.edge.count, isCounter: p.isCounter, settings: own, scan: p, pen: scan.penWidth, tips: tips)
            }
            let (shift, sum, count, bins) = measure(fitted, against: p)
            return Done(path: fitted.path, shift: shift, sum: sum, count: count, bins: bins, area: abs(fitted.path.signedArea) * (p.isCounter ? -1 : 1))
        }

        var out: [RefinedElement] = []
        var report = FidelityReport()
        var bins = [Int](repeating: 0, count: 2001), sum = 0.0, count = 0, area = 0.0, rawArea = 0.0
        var k = 0
        for e in source {
            let n = 1 + e.counters.count
            var el = Element(id: e.id, paths: [], fill: .black, kind: e.kind)
            var shifts: [[Double]] = []
            for _ in 0..<n {
                let r = results[k]
                el.paths.append(r.path); shifts.append(r.shift)
                sum += r.sum; count += r.count; area += r.area; rawArea += scan.contours[jobs[k].contour].area
                for b in 0..<bins.count { bins[b] += r.bins[b] }
                report.maxShift = max(report.maxShift, r.shift.max() ?? 0)
                report.extrema = (report.extrema ?? 0) + r.path.extremumCount
                report.extremaAdded = (report.extremaAdded ?? 0) + r.path.nodes.reduce(0) { $0 + ($1.inserted == true ? 1 : 0) }
                report.tips = (report.tips ?? 0) + r.path.nodes.indices.reduce(0) { $0 + (r.path.nodes[$1].tip == true && r.path.nodes[$1].kind.isSmooth && r.path.extremum(at: $1) == nil ? 1 : 0) }
                for node in r.path.nodes {
                    switch node.kind {
                    case .symmetric: report.symmetric += 1
                    case .smooth: report.smooth += 1
                    case .corner: report.corners += 1
                    case .cusp: report.cusps += 1
                    }
                }
                k += 1
            }
            el.updateBounds()
            report.anchors += el.nodeCount
            report.rawPoints += ([e.outer] + e.counters).reduce(0) { $0 + scan.contours[$1].points.count }
            report.counters += e.counters.count
            if e.kind != .letterform { report.smallMarks += 1 }
            out.append(RefinedElement(element: el, segmentShift: shifts))
        }
        report.elements = out.count
        report.meanShift = count > 0 ? sum / Double(count) : 0
        var acc = 0
        for (i, b) in bins.enumerated() { acc += b; if Double(acc) >= Double(count) * 0.95 { report.typicalShift = Double(i) / 100; break } }
        report.areaChange = rawArea > 0 ? (area - rawArea) / rawArea : 0
        report.penWidth = scan.penWidth
        report.specksRemoved = scan.specks.filter { !restored.contains($0.id) }.count
        report.pinholesFilled = scan.pinholes.count
        return RefineResult(elements: out, report: report)
    }

    /// Distance from the scanned edge to the finished path, sample by sample.
    private static func measure(_ f: CurveFitter.Fitted, against p: EdgeProfile) -> ([Double], Double, Int, [Int]) {
        let n = p.edge.count, m = f.path.nodes.count
        var shift = [Double](repeating: 0, count: m)
        var sum = 0.0, count = 0
        var bins = [Int](repeating: 0, count: 2001)
        let polys: [[Vec2]] = (0..<m).map { i in
            if f.path.isLine(i) { return [f.path.nodes[i].point, f.path.nodes[(i + 1) % m].point] }
            let c = f.path.segment(i)
            let steps = max(6, min(48, Int(c.polygonLength / 2.5)))
            return (0...steps).map { c.point(Double($0) / Double(steps)) }
        }
        for i in 0..<m {
            let a = f.nodeSample[i]
            var b = f.nodeSample[(i + 1) % m]
            if b < a || (b == a && m == 1) { b += n }
            if b == a { shift[i] = Polygon.distance(p.edge[a % n], polys[i][0], polys[i][polys[i].count - 1]); continue }
            if m == 1 { b = a + n }
            // Rounded tips add short pieces, so look three pieces either way.
            let near = Set((-3...3).map { ((i + $0) % m + m) % m })
            for k in a..<b {
                let q = p.edge[k % n]
                var d = Double.infinity
                for s in near {
                    let poly = polys[s]
                    for j in 1..<poly.count { d = min(d, Polygon.distance(q, poly[j - 1], poly[j])) }
                }
                shift[i] = max(shift[i], d)
                sum += d; count += 1
                bins[min(2000, Int(d * 100))] += 1
            }
        }
        return (shift, sum, count, bins)
    }

    /// Independent check: draws the finished paths back to pixels, traces them again, and compares
    /// the number of pieces and counters with the scan.
    public static func verify(_ art: Artwork, scan: ScanAnalysis, scale: Double = 2) throws -> (pieces: Int, counters: Int, overlap: Double) {
        let w = Int(Double(scan.width) * scale), h = Int(Double(scan.height) * scale)
        let polys = art.elements.flatMap { $0.paths.map { $0.flattened(tolerance: 0.05).map { $0 * scale } } }
        let cov = Rasterizer.coverage(of: polys, width: w, height: h)
        let traced = try ContourTracer.trace(InkField(width: w, height: h, ink: cov), level: 0.5)
        let kept = Set(scan.elements.map { $0.outer } + scan.elements.flatMap { $0.counters })
        let raw = kept.map { scan.contours[$0].points.map { $0 * scale } }
        let ref = Rasterizer.coverage(of: raw, width: w, height: h)
        var inter = 0.0, uni = 0.0
        for i in 0..<(w * h) { inter += Double(min(cov[i], ref[i])); uni += Double(max(cov[i], ref[i])) }
        return (traced.filter { !$0.isCounter && $0.area > 4 }.count, traced.filter { $0.isCounter && $0.area < -4 }.count, uni > 0 ? inter / uni : 1)
    }
}

extension EdgeProfile {
    func moved(by d: Vec2) -> EdgeProfile {
        EdgeProfile(contour: contour, isCounter: isCounter, step: step, edge: edge.map { $0 + d }, base: base.map { $0 + d }, width: width, gap: gap,
                    turnShort: turnShort, turnMid: turnMid, turnLong: turnLong, armMid: armMid, armLong: armLong, roughness: roughness, scale: scale)
    }
}
