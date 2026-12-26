import WASILibc

// Stand-ins for the few Foundation pieces the engine touches. The page runs it on one thread.
public final class NSLock { public init() {}; public func lock() {}; public func unlock() {} }
public protocol LocalizedError: Error { var errorDescription: String? { get } }
public enum DispatchQueue { public static func concurrentPerform(iterations: Int, execute: (Int) -> Void) { for i in 0..<iterations { execute(i) } } }
extension String { var capitalized: String { prefix(1).uppercased() + dropFirst() } }

// MARK: State shared with the page

nonisolated(unsafe) var source: SourceImage?
nonisolated(unsafe) var field: InkField?
nonisolated(unsafe) var fieldKey: (Int32, Int32, Double) = (-1, -1, -1)
nonisolated(unsafe) var scan: ScanAnalysis?
nonisolated(unsafe) var out: [Double] = []
nonisolated(unsafe) var outF: [Float] = []

@_expose(wasm, "tt_alloc") @_cdecl("tt_alloc") public func tt_alloc(_ n: Int32) -> UnsafeMutableRawPointer { UnsafeMutableRawPointer.allocate(byteCount: Int(n), alignment: 8) }
@_expose(wasm, "tt_free") @_cdecl("tt_free") public func tt_free(_ p: UnsafeMutableRawPointer) { p.deallocate() }

@_expose(wasm, "tt_load") @_cdecl("tt_load") public func tt_load(_ p: UnsafePointer<UInt8>, _ w: Int32, _ h: Int32) {
    field = nil; scan = nil
    source = SourceImage(width: Int(w), height: Int(h), rgba: Array(UnsafeBufferPointer(start: p, count: Int(w) * Int(h) * 4)))
}

/// Reads the ink. Returns 0 when done, 1 when no ink was found.
@_expose(wasm, "tt_analyse") @_cdecl("tt_analyse")
public func tt_analyse(_ polarity: Int32, _ even: Int32, _ denoise: Double, _ threshold: Double, _ noise: Double, _ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> Int32 {
    guard let source else { return 1 }
    var s = ScanSettings()
    s.polarity = polarity == 1 ? .dark : polarity == 2 ? .light : .automatic
    s.evenLighting = even != 0; s.denoise = denoise; s.threshold = threshold; s.noiseRemoval = noise
    do {
        if field == nil || fieldKey != (polarity, even, denoise) {
            field = try InkFieldBuilder.build(from: source, settings: s)
            fieldKey = (polarity, even, denoise)
        }
        scan = try RefineEngine.analyse(field!, settings: s, region: x1 > x0 ? Box(minX: x0, minY: y0, maxX: x1, maxY: y1) : nil)
        return 0
    } catch { scan = nil; return 1 }
}

/// `p` holds 10 settings, then brush strokes as (x, y, radius, strength), then ids of specks to keep, then ids of the
/// only pieces that get extremum nodes (`only` is -1 for all).
/// Result: 18 report values, element count, then for each element: id, kind, path count, and for each path:
/// counter flag, node count, and 9 values per node (point, handle in, handle out, kind, edge shift, added extremum).
@_expose(wasm, "tt_refine") @_cdecl("tt_refine")
public func tt_refine(_ p: UnsafePointer<Double>, _ strokes: Int32, _ keep: Int32, _ only: Int32) -> Int32 {
    guard let scan else { return 0 }
    var s = RefineSettings()
    s.curveSmoothness = p[0]; s.anchorReduction = p[1]; s.shapePreservation = p[2]; s.cornerSensitivity = p[3]
    s.handleOptimization = p[4]; s.detailPreservation = p[5]; s.strokeThickness = p[6]
    s.cornerRounding = p[7]; s.strokeStraightness = p[8]; s.addExtrema = p[9] > 0
    var k = 10
    var brush: [DetailStroke] = []
    for _ in 0..<Int(strokes) { brush.append(DetailStroke(center: Vec2(p[k], p[k + 1]), radius: p[k + 2], strength: p[k + 3])); k += 4 }
    var ids = Set<Int>()
    for _ in 0..<Int(keep) { ids.insert(Int(p[k])); k += 1 }
    var chosen: Set<Int>? = only < 0 ? nil : []
    if only > 0 { for _ in 0..<Int(only) { chosen!.insert(Int(p[k])); k += 1 } }
    guard let r = try? RefineEngine.refine(scan, settings: s, strokes: brush, restored: ids, extremaOnly: chosen) else { return 0 }
    let q = r.report
    out = [q.maxShift, q.meanShift, q.typicalShift, q.areaChange, q.penWidth, Double(q.rawPoints), Double(q.anchors), Double(q.elements), Double(q.counters),
           Double(q.specksRemoved), Double(q.pinholesFilled), Double(q.symmetric), Double(q.smooth), Double(q.corners), Double(q.cusps),
           scan.inkColor.r, scan.inkColor.g, scan.inkColor.b, Double(r.elements.count)]
    for item in r.elements {
        let e = item.element
        out.append(Double(e.id)); out.append(e.kind == .dot ? 1 : e.kind == .mark ? 2 : 0); out.append(Double(e.paths.count))
        for (pi, path) in e.paths.enumerated() {
            out.append(path.isCounter ? 1 : 0); out.append(Double(path.nodes.count))
            for (i, n) in path.nodes.enumerated() {
                out += [n.point.x, n.point.y, n.handleIn.x, n.handleIn.y, n.handleOut.x, n.handleOut.y,
                        n.kind == .symmetric ? 0 : n.kind == .smooth ? 1 : n.kind == .corner ? 2 : 3, item.segmentShift[pi][i], n.tip == true ? 2 : n.inserted == true ? 1 : 0]
            }
        }
    }
    return Int32(out.count)
}
@_expose(wasm, "tt_result") @_cdecl("tt_result") public func tt_result() -> UnsafePointer<Double>? { out.withUnsafeBufferPointer { $0.baseAddress } }

/// Every edge point of the scan as x, y pairs, for the "before" view.
@_expose(wasm, "tt_edges") @_cdecl("tt_edges") public func tt_edges() -> Int32 {
    outF = []
    if let scan { for e in scan.elements { for c in [e.outer] + e.counters { for q in scan.contours[c].points { outF.append(Float(q.x)); outF.append(Float(q.y)) } } } }
    return Int32(outF.count)
}
/// Specks left out, as id, x, y, width, height.
@_expose(wasm, "tt_specks") @_cdecl("tt_specks") public func tt_specks() -> Int32 {
    outF = []
    if let scan { for e in scan.specks { outF += [Float(e.id), Float(e.bounds.minX), Float(e.bounds.minY), Float(e.bounds.width), Float(e.bounds.height)] } }
    return Int32(outF.count)
}
@_expose(wasm, "tt_floats") @_cdecl("tt_floats") public func tt_floats() -> UnsafePointer<Float>? { outF.withUnsafeBufferPointer { $0.baseAddress } }
