import XCTest
@testable import TarteeshCore

final class EngineTests: XCTestCase {
    // A pen-like shape with four sharp corners, a long sweep, and a counter.
    func shape(_ scale: Double, _ at: Vec2) -> [[Vec2]] {
        func pt(_ x: Double, _ y: Double) -> Vec2 { Vec2(x * scale + at.x, y * scale + at.y) }
        func smooth(_ c: [Cubic]) -> [Vec2] {
            var out: [Vec2] = []
            for s in c { for i in 0..<60 { out.append(s.point(Double(i) / 60)) } }
            return out
        }
        let outer = smooth([
            Cubic(pt(10, 10), pt(18, 12), pt(26, 14), pt(34, 18)),
            Cubic(pt(34, 18), pt(30, 60), pt(40, 110), pt(90, 112)),
            Cubic(pt(90, 112), pt(130, 113), pt(160, 90), pt(170, 60)),
            Cubic(pt(170, 60), pt(180, 68), pt(188, 74), pt(196, 78)),
            Cubic(pt(196, 78), pt(180, 125), pt(140, 145), pt(90, 144)),
            Cubic(pt(90, 144), pt(20, 143), pt(4, 80), pt(10, 10)),
        ])
        let hole = smooth([
            Cubic(pt(80, 120), pt(86, 124), pt(100, 124), pt(108, 122)),
            Cubic(pt(108, 122), pt(104, 134), pt(86, 136), pt(80, 120)),
        ])
        return [outer, hole.reversed()]
    }

    func scan(_ polys: [[Vec2]], _ w: Int, _ h: Int, rough: Double, bilevel: Bool, seed: UInt64 = 7) -> SourceImage {
        var s = seed
        func rnd() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double((s >> 33) % 100000) / 100000 - 0.5 }
        // Push the outline in and out at random to imitate rough ink, then rasterize.
        let noisy = polys.map { p -> [Vec2] in
            let n = p.count
            let knots = (0..<(n / 5 + 1)).map { _ in rnd() * 2 * rough }
            return (0..<n).map { i in
                let t = (p[(i + 1) % n] - p[(i - 1 + n) % n]).normalized
                let f = Double(i) / 5, a = Int(f)
                let v = knots[a] + (knots[(a + 1) % knots.count] - knots[a]) * (f - Double(a))
                return p[i] + t.inwardNormal * v
            }
        }
        let c = Rasterizer.coverage(of: noisy, width: w, height: h)
        var px = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            let v = bilevel ? (c[i] >= 0.5 ? 0 : 255) : UInt8((1 - c[i]) * 255)
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v
        }
        return SourceImage(width: w, height: h, rgba: px)
    }

    func run(_ img: SourceImage, _ s: RefineSettings = Preset.professional.settings) throws -> (ScanAnalysis, RefineResult) {
        let f = try InkFieldBuilder.build(from: img, settings: ScanSettings())
        let a = try RefineEngine.analyse(f, settings: ScanSettings())
        return (a, try RefineEngine.refine(a, settings: s))
    }

    func deviation(_ pts: [Vec2], from truth: [[Vec2]]) -> (mean: Double, max: Double) {
        var sum = 0.0, worst = 0.0
        for q in pts {
            var d = Double.infinity
            for p in truth { for i in 0..<p.count { d = min(d, Polygon.distance(q, p[i], p[(i + 1) % p.count])) } }
            sum += d; worst = max(worst, d)
        }
        return (sum / Double(pts.count), worst)
    }

    func testRecoversTheOriginalCurveBetterThanTheScan() throws {
        for (rough, bilevel) in [(0.0, true), (0.0, false), (1.2, true), (2.0, true)] {
            let truth = shape(2.5, Vec2(20, 20))
            var pointed = Preset.subtle.settings
            pointed.cornerRounding = 0
            let (a, r) = try run(scan(truth, 560, 420, rough: rough, bilevel: bilevel), pointed)
            XCTAssertEqual(r.report.elements, 1); XCTAssertEqual(r.report.counters, 1)
            let raw = deviation(a.contours.flatMap { $0.points }, from: truth)
            let got = deviation(r.elements.flatMap { $0.element.paths.flatMap { $0.flattened(tolerance: 0.2) } }, from: truth)
            print("rough \(rough) bilevel \(bilevel): scan \(raw), refined \(got), anchors \(r.report.anchors), shift \(r.report.maxShift)")
            if rough > 0 { XCTAssertLessThan(got.mean, raw.mean * 0.85) } else { XCTAssertLessThan(got.mean, 0.26) }
            XCTAssertLessThan(got.max, rough > 1.5 ? 5.2 : 3.6)
            XCTAssertLessThan(abs(r.report.areaChange), 0.004)
        }
    }

    func testCornersStayPointedWithoutRounding() throws {
        let truth = shape(2.5, Vec2(20, 20))
        var s = Preset.professional.settings
        s.cornerRounding = 0
        let (_, r) = try run(scan(truth, 560, 420, rough: 0.8, bilevel: true), s)
        let corners = r.elements[0].element.paths[0].nodes.filter { !$0.kind.isSmooth }
        for c in [Vec2(45, 45), Vec2(105, 65), Vec2(445, 170), Vec2(510, 215)] {
            let d = corners.map { $0.point.distance(to: c) }.min() ?? .infinity
            XCTAssertLessThan(d, 2.5, "corner at \(c) moved or was rounded off")
        }
        XCTAssertLessThanOrEqual(corners.count, 6)
    }

    func testTipsAreRoundedALittle() throws {
        let truth = shape(2.5, Vec2(20, 20))
        for addExtrema in [true, false] {
            var s = Preset.professional.settings
            s.addExtrema = addExtrema
            let (a, r) = try run(scan(truth, 560, 420, rough: 0.8, bilevel: true), s)
            let path = r.elements[0].element.paths[0]
            XCTAssertTrue(path.nodes.allSatisfy { $0.kind.isSmooth }, "a pointed end was left")
            XCTAssertGreaterThanOrEqual(path.nodes.filter { $0.tip == true }.count, 4)
            let line = path.flattened(tolerance: 0.02)
            for c in [Vec2(45, 45), Vec2(105, 65), Vec2(445, 170), Vec2(510, 215)] {
                var d = Double.infinity
                for i in line.indices { d = min(d, Polygon.distance(c, line[i], line[(i + 1) % line.count])) }
                XCTAssertGreaterThan(d, 0.02 * a.penWidth, "\(c) is still pointed")
                XCTAssertLessThan(d, 0.2 * a.penWidth, "\(c) lost too much")
            }
        }
    }

    /// A stroke whose edge has an elbow and a waver, as an unsteady hand leaves them.
    func testStrokesRunInOneSweep() throws {
        func arc(_ r: Double, _ f: (Double) -> Double) -> [Vec2] {
            (0...400).map { i in let a = Double.pi * (0.55 + 0.9 * Double(i) / 400), q = r + f(Double(i) / 400); return Vec2(330 + q * cos(a), 220 + q * sin(a)) }
        }
        func bump(_ t: Double, _ at: Double, _ wide: Double) -> Double { exp(-pow((t - at) / wide, 2)) }
        let outer = arc(180) { 2.2 * sin($0 * 26) * bump($0, 0.5, 0.3) }, inner = arc(140) { -3 * bump($0, 0.35, 0.05) }
        let (a, r) = try run(scan([outer + inner.reversed()], 400, 440, rough: 0.3, bilevel: true))
        let path = r.elements[0].element.paths[0]
        // Around a plain arc the outline never changes the way it bends, except at the ends.
        var changes = 0, last = 0.0
        for i in path.nodes.indices {
            let c = path.segment(i)
            for k in 1..<40 {
                let q = c.point(Double(k) / 40), angle = atan2(q.y - 220, q.x - 330), t = ((angle < 0 ? angle + 2 * Double.pi : angle) / Double.pi - 0.55) / 0.9
                guard t > 0.12, t < 0.88 else { last = 0; continue }
                let bend = c.curvature(Double(k) / 40)
                if last != 0, bend * last < 0, abs(bend) > 0.0004 { changes += 1 }
                last = bend
            }
        }
        XCTAssertEqual(changes, 0, "the stroke still wavers")
        XCTAssertLessThan(r.report.meanShift, 0.05 * a.penWidth)
        XCTAssertLessThanOrEqual(path.nodes.count, 16)
    }

    func testDotsKeepTheirPlace() throws {
        var polys: [[Vec2]] = []
        var centres: [Vec2] = []
        for i in 0..<12 {
            let c = Vec2(40 + Double(i % 4) * 60.37, 40 + Double(i / 4) * 60.61)
            centres.append(c)
            polys.append([c + Vec2(0, -11), c + Vec2(9, 0), c + Vec2(0, 11), c + Vec2(-9, 0)])
        }
        let (_, r) = try run(scan(polys, 280, 220, rough: 0, bilevel: true), Preset.precision.settings)
        XCTAssertEqual(r.report.elements, 12)
        for e in r.elements {
            let p = e.element.paths[0].flattened(tolerance: 0.05)
            var c = Vec2.zero, a = 0.0
            for i in 0..<p.count { let u = p[i], v = p[(i + 1) % p.count], k = u.cross(v); a += k; c += (u + v) * (k / 3) }
            c = c * (1 / a)
            XCTAssertLessThan(centres.map { $0.distance(to: c) }.min()!, 0.35)
        }
    }

    func testRoundShapesGetNoCorners() throws {
        var polys: [[Vec2]] = []
        for (k, r) in [8.0, 12, 18, 30].enumerated() {
            var ring: [Vec2] = []
            for i in 0..<200 {
                let a = Double(i) * Double.pi / 100
                ring.append(Vec2(50 + Double(k) * 80 + r * cos(a), 45 + r * sin(a)))
            }
            polys.append(ring)
        }
        for p in Preset.allCases {
            let (_, r) = try run(scan(polys, 370, 90, rough: 0, bilevel: true), p.settings)
            XCTAssertEqual(r.report.corners + r.report.cusps, 0, "\(p) put corners on a circle")
            for (e, r0) in zip(r.elements.sorted { $0.element.bounds.minX < $1.element.bounds.minX }, [8.0, 12, 18, 30]) {
                XCTAssertEqual((e.element.paths[0].signedArea / .pi).squareRoot(), r0, accuracy: 0.15)
            }
        }
    }

    func testRasterizerCoverage() {
        let c = Rasterizer.coverage(of: [[Vec2(1.5, 1), Vec2(4.25, 1), Vec2(4.25, 3.5), Vec2(1.5, 3.5)]], width: 8, height: 6)
        XCTAssertEqual(c.reduce(0, +), Float(2.75 * 2.5), accuracy: 1e-4)
        XCTAssertEqual(c[1 * 8 + 1], 0.5, accuracy: 1e-5)
    }

    func testStrokeThicknessMovesBothEdges() throws {
        let bar = [[Vec2(20, 20), Vec2(220, 20), Vec2(220, 50), Vec2(20, 50)]]
        var s = Preset.professional.settings
        s.strokeThickness = 4
        let (_, r) = try run(scan(bar, 240, 70, rough: 0, bilevel: false), s)
        let b = r.elements[0].element.bounds
        XCTAssertEqual(b.height, 34, accuracy: 0.6); XCTAssertEqual(b.width, 204, accuracy: 0.8)
    }

    func testSVGRoundTrip() throws {
        let (_, r) = try run(scan(shape(2, Vec2(10, 10)), 420, 320, rough: 0.5, bilevel: true))
        let art = Artwork(width: 420, height: 320, dpi: 600, elements: r.elements.map { $0.element })
        let svg = SVGWriter.svg(art)
        let back = try SVGReader.read(Data(svg.utf8))
        XCTAssertEqual(back.paths.count, 2)
        XCTAssertEqual(back.anchorCount, art.nodeCount)
        XCTAssertEqual(abs(back.paths[0].signedArea), abs(art.elements[0].paths[0].signedArea), accuracy: abs(art.elements[0].paths[0].signedArea) * 0.001)
        XCTAssertFalse(svg.contains("nan"))
    }

    func testEditingKeepsTheCurve() throws {
        let (_, r) = try run(scan(shape(2, Vec2(10, 10)), 420, 320, rough: 0.5, bilevel: true))
        var p = r.elements[0].element.paths[0]
        let area = p.signedArea, n = p.nodes.count
        _ = p.insertNode(segment: 2, t: 0.4)
        XCTAssertEqual(p.nodes.count, n + 1); XCTAssertEqual(p.signedArea, area, accuracy: 1e-6)
        p.removeNode(3)
        XCTAssertEqual(p.nodes.count, n); XCTAssertEqual(p.signedArea, area, accuracy: abs(area) * 0.01)
    }

    func testFullRoundingLeavesNoCornerButKeepsCusps() throws {
        var s = Preset.professional.settings
        s.cornerRounding = 1
        let (_, r) = try run(scan(shape(2.5, Vec2(20, 20)), 560, 420, rough: 0.8, bilevel: true), s)
        XCTAssertEqual(r.report.corners, 0)
        XCTAssertLessThan(r.report.maxShift, r.report.penWidth * 0.24)
        XCTAssertLessThan(abs(r.report.areaChange), 0.02)
    }

    func testStraightnessSteadiesAWaveringStemButKeepsABow() throws {
        // A stem that wavers by 1.4 px, and one that bows by 12 px on purpose.
        func stem(_ f: (Double) -> Double) -> [Vec2] {
            var a: [Vec2] = [], b: [Vec2] = []
            for i in 0...300 { let y = 20 + Double(i); a.append(Vec2(60 + f(Double(i)), y)); b.append(Vec2(92 + f(Double(i)), y)) }
            return b + a.reversed()
        }
        var s = Preset.professional.settings
        func middle(_ poly: [Vec2], _ straight: Double) throws -> (wobble: Double, bow: Double) {
            s.strokeStraightness = straight
            let (_, r) = try run(scan([poly], 180, 340, rough: 0, bilevel: false), s)
            let outline = r.elements[0].element.paths[0]
            var dense: [Vec2] = []
            for i in outline.nodes.indices { let c = outline.segment(i); for k in 0...400 { dense.append(c.point(Double(k) / 400)) } }
            let p = dense.filter { $0.y > 60 && $0.y < 280 && $0.x < 90 }.sorted { $0.y < $1.y }
            func x(_ y: Double) -> Double { p.min { abs($0.y - y) < abs($1.y - y) }!.x }
            // Deviation from the parabola through three points
            var worst = 0.0
            for q in p { let t = (q.y - 60) / 220, l0 = 2 * (t - 0.5) * (t - 1), l1 = -4 * t * (t - 1), l2 = 2 * t * (t - 0.5); worst = max(worst, abs(q.x - (x(60) * l0 + x(170) * l1 + x(280) * l2))) }
            return (worst, x(170) - (x(60) + x(280)) / 2)
        }
        let waver = stem { 1.4 * sin($0 / 11) }
        let loose = try middle(waver, 0), steady = try middle(waver, 1)
        print("stem waver without \(loose.wobble), with \(steady.wobble)")
        XCTAssertLessThan(steady.wobble, max(0.05, loose.wobble * 0.6))
        let bow = stem { 12 * (1 - pow($0 / 150 - 1, 2)) }
        XCTAssertEqual(try middle(bow, 1).bow, try middle(bow, 0).bow, accuracy: 0.3)
    }

    func testOldProjectSettingsStillOpen() throws {
        let old = Data(#"{"curveSmoothness":0.4,"anchorReduction":0.5,"shapePreservation":0.6,"cornerSensitivity":0.5,"handleOptimization":0.6,"detailPreservation":0.5,"strokeThickness":0}"#.utf8)
        let s = try JSONDecoder().decode(RefineSettings.self, from: old)
        XCTAssertEqual(s.curveSmoothness, 0.4); XCTAssertEqual(s.cornerRounding, 0); XCTAssertEqual(s.strokeStraightness, 0); XCTAssertFalse(s.addExtrema)
        let node = try JSONDecoder().decode(Node.self, from: Data(#"{"point":[1,2],"handleIn":[1,2],"handleOut":[1,2],"kind":"corner"}"#.utf8))
        XCTAssertNil(node.inserted)
        XCTAssertEqual(try JSONDecoder().decode(RefineSettings.self, from: JSONEncoder().encode(Preset.precision.settings)), Preset.precision.settings)
    }

    // MARK: Extremum nodes

    /// Brute-force check: every point where the outline turns back by more than the threshold must carry an anchor.
    func missedExtrema(_ p: BezierPath) -> Int {
        var missed = 0
        for i in 0..<p.nodes.count where !p.isLine(i) {
            let s = p.segment(i)
            for h in [true, false] {
                let v = (0...2000).map { k -> Double in let q = s.point(Double(k) / 2000); return h ? q.x : q.y }
                for k in 1..<2000 where (v[k] - v[k - 1]) * (v[k + 1] - v[k]) < 0 {
                    // Inside a segment nothing may turn back noticeably on both sides.
                    let left = v[0..<k].map { abs($0 - v[k]) }.max()!, right = v[(k + 1)...].map { abs($0 - v[k]) }.max()!
                    if min(left, right) > 0.35 { missed += 1 }
                }
            }
        }
        return missed
    }

    func testDerivativeRootsOfACubic() {
        // An arch: level at the top in the middle, never upright inside.
        let c = Cubic(Vec2(0, 0), Vec2(0, -40), Vec2(100, -40), Vec2(100, 0))
        XCTAssertEqual(c.extremumParameters(horizontal: false).count, 1)
        XCTAssertEqual(c.extremumParameters(horizontal: false)[0], 0.5, accuracy: 1e-12)
        XCTAssertTrue(c.extremumParameters(horizontal: true).isEmpty)
        // An S that levels out without turning back has no extremum.
        XCTAssertTrue(Cubic(Vec2(0, 0), Vec2(30, 30), Vec2(60, 30), Vec2(90, 60)).extremumParameters(horizontal: false).isEmpty)
        // A curve that swings both ways has two.
        XCTAssertEqual(Cubic(Vec2(0, 0), Vec2(200, 10), Vec2(-100, 20), Vec2(100, 30)).extremumParameters(horizontal: true).count, 2)
        XCTAssertTrue(Cubic(Vec2(0, 0), Vec2(1, 1), Vec2(2, 2), Vec2(3, 3)).extremumParameters(horizontal: true).isEmpty)
    }

    func testInsertionDoesNotMoveTheCurve() {
        // A tilted oval with one anchor at each end and none at its extremes.
        func turned(_ x: Double, _ y: Double) -> Vec2 { Vec2(x, y).rotated(by: 0.6) + Vec2(300, 300) }
        var p = BezierPath(nodes: [
            Node(point: turned(-150, 0), handleIn: turned(-150, 80), handleOut: turned(-150, -80), kind: .symmetric),
            Node(point: turned(150, 0), handleIn: turned(150, -80), handleOut: turned(150, 80), kind: .symmetric),
        ])
        let before = p.flattened(tolerance: 0.001), area = p.signedArea
        XCTAssertEqual(p.insertExtrema(), 4)
        XCTAssertEqual(p.nodes.count, 6); XCTAssertEqual(p.extremumCount, 4); XCTAssertEqual(missedExtrema(p), 0)
        XCTAssertEqual(p.signedArea, area, accuracy: 1e-6)
        for q in before { XCTAssertLessThan(p.nearest(to: q)!.distance, 1e-3) }
        XCTAssertEqual(Set(p.nodes.indices.compactMap { p.extremum(at: $0) }), Set(ExtremumSide.allCases))
        for n in p.nodes where n.inserted == true {
            let upright = n.handleIn.x == n.point.x && n.handleOut.x == n.point.x, level = n.handleIn.y == n.point.y && n.handleOut.y == n.point.y
            XCTAssertTrue(upright || level)
        }
        // Doing it twice changes nothing.
        XCTAssertEqual(p.insertExtrema(), 0)
    }

    func testRemovingAnAddedAnchorGivesTheCurveBack() {
        let c = Cubic(Vec2(0, 0), Vec2(10, -90), Vec2(220, -60), Vec2(200, 80))
        for t in [0.02, 0.3, 0.5, 0.97] {
            var p = BezierPath(nodes: [
                Node(point: c.p0, handleIn: Vec2(-40, 30), handleOut: c.c1, kind: .corner), Node(point: c.p3, handleIn: c.c2, handleOut: Vec2(150, 160), kind: .corner),
                Node(point: Vec2(60, 150), handleIn: Vec2(90, 170), handleOut: Vec2(20, 120), kind: .corner),
            ])
            let i = p.insertNode(segment: 0, t: t); p.removeNode(i)
            XCTAssertEqual(p.nodes.count, 3)
            XCTAssertLessThan(p.nodes[0].handleOut.distance(to: c.c1), 1e-6); XCTAssertLessThan(p.nodes[1].handleIn.distance(to: c.c2), 1e-6)
        }
    }

    func testSpareAnchorBesideAnExtremumIsRemoved() {
        // An oval with its four extremes, and one more anchor a hair from the top one.
        let k = 0.5522847498
        func n(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double) -> Node { Node(point: Vec2(x, y), handleIn: Vec2(x - dx, y - dy), handleOut: Vec2(x + dx, y + dy), kind: .symmetric) }
        var p = BezierPath(nodes: [n(0, -60, 100 * k, 0), n(100, 0, 0, 60 * k), n(0, 60, -100 * k, 0), n(-100, 0, 0, -60 * k)])
        let whole = p, i = p.insertNode(segment: 0, t: 0.006)
        p.nodes[i].inserted = true
        XCTAssertEqual(p.nodes.count, 5)
        XCTAssertEqual(p.tidyExtrema(near: 2), [i])
        XCTAssertEqual(p.nodes.count, 4); XCTAssertEqual(p.extremumCount, 4)
        XCTAssertEqual(p.signedArea, whole.signedArea, accuracy: 1e-3)
        XCTAssertEqual(p.tidyExtrema(near: 2), [])
    }

    func testBumpsAndNicksAreDrawnOverButTeethStay() throws {
        // A straight bar with a blob of ink on its top edge and a nick in its lower edge.
        var bar: [Vec2] = []
        for i in 0...260 { bar.append(Vec2(40 + Double(i), 60 + 0.02 * Double(i))) }
        for i in (0...260).reversed() { bar.append(Vec2(40 + Double(i), 96 + 0.02 * Double(i))) }
        func disc(_ c: Vec2, _ r: Double) -> [Vec2] { (0..<60).map { let a = Double($0) * .pi / 30; return Vec2(c.x + r * cos(a), c.y + r * sin(a)) } }
        func ink(_ on: [[Vec2]], _ off: [[Vec2]]) -> SourceImage {
            let a = Rasterizer.coverage(of: on, width: 340, height: 160), b = off.isEmpty ? [Float](repeating: 0, count: 340 * 160) : Rasterizer.coverage(of: off, width: 340, height: 160)
            var px = [UInt8](repeating: 255, count: 340 * 160 * 4)
            for i in 0..<(340 * 160) { let v = UInt8(max(0, min(255, 255 * (1 - Double(a[i]) * (1 - Double(b[i])))))); px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v }
            return SourceImage(width: 340, height: 160, rgba: px)
        }
        let union = bar + []
        let (_, clean) = try run(ink([union], []))
        var bumped: [Vec2] = []
        for q in bar { bumped.append(q); if abs(q.x - 150) < 0.5, q.y < 80 { for k in 0...20 { let a = Double.pi + Double(k) * .pi / 20; bumped.append(Vec2(156 + 6 * cos(a), q.y + 6 * sin(a))) } } }
        let (_, r) = try run(ink([bumped], [disc(Vec2(220, 100.5), 6)]))
        for (e, t) in zip(r.elements, clean.elements) {
            let truth = [t.element.paths[0].flattened(tolerance: 0.05)]
            XCTAssertLessThan(deviation(e.element.paths[0].flattened(tolerance: 0.2), from: truth).max, 1.6)
        }
        XCTAssertEqual(r.report.anchors, clean.report.anchors)
        // A tooth as tall as half the stroke is part of the letter.
        var tooth: [Vec2] = []
        for q in bar { tooth.append(q); if abs(q.x - 150) < 0.5, q.y < 80 { tooth.append(Vec2(158, 38)); tooth.append(Vec2(166, q.y + 0.3)) } }
        let (_, k) = try run(ink([tooth], []))
        XCTAssertLessThan(k.elements[0].element.bounds.minY, 43)
    }

    func testCornersAndTerminalsAreNotExtrema() {
        // A diamond: its four tips are the extremes of the box, but they are corners.
        func corner(_ x: Double, _ y: Double) -> Node { Node(point: Vec2(x, y), handleIn: Vec2(x, y), handleOut: Vec2(x, y), kind: .corner) }
        var d = BezierPath(nodes: [corner(50, 0), corner(100, 50), corner(50, 100), corner(0, 50)])
        XCTAssertEqual(d.insertExtrema(), 0); XCTAssertEqual(d.extremumCount, 0)
    }

    func testRefinedShapesHaveEveryExtremum() throws {
        for preset in Preset.allCases {
            var on = preset.settings, off = preset.settings
            on.addExtrema = true; off.addExtrema = false
            let img = scan(shape(2.5, Vec2(20, 20)), 560, 420, rough: 1.2, bilevel: true)
            let (_, a) = try run(img, on), (_, b) = try run(img, off)
            for e in a.elements { for p in e.element.paths { XCTAssertEqual(missedExtrema(p), 0) } }
            XCTAssertGreaterThan(a.report.extrema ?? 0, 4)
            // Whatever is announced as an extremum node really is one.
            for e in a.elements { for p in e.element.paths { for i in p.nodes.indices where p.nodes[i].inserted == true { XCTAssertNotNil(p.extremum(at: i)) } } }
            // The same shape with fewer nodes, and nearly all of them on corners and extrema.
            XCTAssertLessThanOrEqual(a.report.anchors, b.report.anchors + 4)
            XCTAssertLessThan(a.report.maxShift, a.report.penWidth * 0.13)
            let between = a.report.anchors - a.report.corners - a.report.cusps - (a.report.extrema ?? 0)
            XCTAssertLessThanOrEqual(Double(between), 0.2 * Double(a.report.anchors))
            XCTAssertTrue(b.elements.allSatisfy { $0.element.paths.allSatisfy { $0.nodes.allSatisfy { $0.inserted == nil } } })
        }
    }

    func testRoundDotsGetExactlyFourNodesAtTheirExtremes() throws {
        var ring: [Vec2] = []
        for i in 0..<400 { let a = Double(i) * .pi / 200; ring.append(Vec2(80 + 45 * cos(a), 80 + 45 * sin(a))) }
        let (_, r) = try run(scan([ring], 160, 160, rough: 0, bilevel: false))
        let p = r.elements[0].element.paths[0]
        XCTAssertEqual(p.extremumCount, 4)
        XCTAssertLessThanOrEqual(p.nodes.count, 6)
        for n in p.nodes.indices { if let s = p.extremum(at: n) { let q = p.nodes[n].point - Vec2(80, 80); XCTAssertLessThan(min(abs(q.x), abs(q.y)), 2.5, "\(s)") } }
    }

    func testExtremaOnlyOnChosenPieces() throws {
        let two = shape(1.2, Vec2(20, 20)) + shape(1.2, Vec2(290, 20))
        let f = try InkFieldBuilder.build(from: scan(two, 560, 220, rough: 0.5, bilevel: true), settings: ScanSettings())
        let a = try RefineEngine.analyse(f, settings: ScanSettings())
        let first = a.elements[0].id
        let r = try RefineEngine.refine(a, settings: Preset.professional.settings, extremaOnly: [first])
        for e in r.elements { XCTAssertEqual(e.element.paths.contains { $0.nodes.contains { $0.inserted == true } }, e.element.id == first) }
    }

    func testBatchNamesKeepOriginalsAndNeverCollide() {
        XCTAssertEqual(BatchFiles.outputNames(["Calligraphy_01.png", "Calligraphy_02.PNG", "calligraphy_01.png", "a.b.png"]),
                       ["Calligraphy_01.svg", "Calligraphy_02.svg", "calligraphy_01 (2).svg", "a.b.svg"])
        let there: Set = ["x.svg", "x (2).svg"]
        XCTAssertEqual(BatchFiles.freeName("x.svg", exists: there.contains), "x (3).svg")
        XCTAssertEqual(BatchFiles.freeName("y.svg", exists: there.contains), "y.svg")
    }

    func testZip() throws {
        let files = [(name: "ترتيش 01.svg", data: Data("<svg>one</svg>".utf8)), (name: "two.svg", data: Data(repeating: 65, count: 5000))]
        XCTAssertEqual(BatchFiles.crc32(Data("123456789".utf8)), 0xcbf43926)
        try BatchFiles.zip(files) { _ in nil }.write(to: URL(fileURLWithPath: "/tmp/tarteesh-test.zip"))
    }

    func testCancellation() throws {
        let img = scan(shape(2, Vec2(10, 10)), 420, 320, rough: 0, bilevel: true)
        let t = CancelToken(); t.cancel()
        XCTAssertThrowsError(try InkFieldBuilder.build(from: img, settings: ScanSettings(), token: t))
    }
}
