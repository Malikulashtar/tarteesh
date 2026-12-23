import Foundation
import TarteeshCore

// Command-line front end to the engine, for testing and batch work.
// Reads binary PPM/PGM images. Usage:
//   tarteesh-cli input.ppm output.svg [--preset subtle|professional|precision] [--dpi 600] [--threshold 0.5] [--set name=value] [--verify] [--debug nodes.json]

func readPNM(_ path: String) throws -> SourceImage {
    let d = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
    var i = 0
    func token() -> String {
        while i < d.count {
            if d[i] == 35 { while i < d.count && d[i] != 10 { i += 1 } } else if d[i] <= 32 { i += 1 } else { break }
        }
        var s = ""
        while i < d.count && d[i] > 32 { s.append(Character(UnicodeScalar(d[i]))); i += 1 }
        return s
    }
    let magic = token()
    guard magic == "P6" || magic == "P5", let w = Int(token()), let h = Int(token()), token() == "255" else { throw TarteeshError.unreadable("Expected an 8-bit binary PPM or PGM.") }
    i += 1
    var out = [UInt8](repeating: 255, count: w * h * 4)
    let c = magic == "P6" ? 3 : 1
    for p in 0..<(w * h) { for k in 0..<3 { out[p * 4 + k] = d[i + p * c + (c == 3 ? k : 0)] } }
    return SourceImage(width: w, height: h, rgba: out)
}

var args = Array(CommandLine.arguments.dropFirst())
func take(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func flag(_ name: String) -> Bool { if let i = args.firstIndex(of: name) { args.remove(at: i); return true }; return false }

let preset = Preset(rawValue: take("--preset") ?? "professional") ?? .professional
let dpi = Double(take("--dpi") ?? "600") ?? 600
var scan = ScanSettings()
if let t = take("--threshold"), let v = Double(t) { scan.threshold = v }
if let t = take("--noise"), let v = Double(t) { scan.noiseRemoval = v }
if let t = take("--denoise"), let v = Double(t) { scan.denoise = v }
var settings = preset.settings
while let kv = take("--set") {
    let p = kv.split(separator: "=")
    guard p.count == 2, let v = Double(p[1]) else { continue }
    switch p[0] {
    case "smooth": settings.curveSmoothness = v
    case "anchors": settings.anchorReduction = v
    case "shape": settings.shapePreservation = v
    case "corners": settings.cornerSensitivity = v
    case "handles": settings.handleOptimization = v
    case "detail": settings.detailPreservation = v
    case "round": settings.cornerRounding = v
    case "straight": settings.strokeStraightness = v
    case "extrema": settings.addExtrema = v > 0
    case "thickness": settings.strokeThickness = v
    default: break
    }
}
let check = flag("--verify")
let debug = take("--debug")
guard args.count >= 2 else { print("usage: tarteesh-cli input.ppm output.svg [options]"); exit(2) }

do {
    func clock() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    let t0 = clock()
    let image = try readPNM(args[0])
    let t1 = clock()
    let field = try InkFieldBuilder.build(from: image, settings: scan)
    let t2 = clock()
    let analysis = try RefineEngine.analyse(field, settings: scan)
    let t3 = clock()
    let result = try RefineEngine.refine(analysis, settings: settings)
    let t4 = clock()
    let art = Artwork(width: Double(image.width), height: Double(image.height), dpi: dpi, elements: result.elements.map { $0.element })
    try SVGWriter.svg(art).write(toFile: args[1], atomically: true, encoding: .utf8)
    let r = result.report
    func f(_ v: Double, _ n: Int = 2) -> String { String(format: "%.\(n)f", v) }
    print("\(args[0].split(separator: "/").last!) \(image.width)x\(image.height) pen \(f(r.penWidth, 1))px noise \(f(field.paperNoise, 3))")
    print("  elements \(r.elements) (\(r.smallMarks) dots/marks) counters \(r.counters) specks \(r.specksRemoved) pinholes \(r.pinholesFilled)")
    print("  points \(r.rawPoints) -> anchors \(r.anchors)  [sym \(r.symmetric) smooth \(r.smooth) corner \(r.corners) cusp \(r.cusps)]")
    print("  extrema \(r.extrema ?? 0), added \(r.extremaAdded ?? 0)")
    print("  shift mean \(f(r.meanShift)) p95 \(f(r.typicalShift)) max \(f(r.maxShift)) px  area \(f(r.areaChange * 100, 3))%")
    print("  time read \(f(t1 - t0)) field \(f(t2 - t1)) analyse \(f(t3 - t2)) refine \(f(t4 - t3)) s")
    if check {
        let v = try RefineEngine.verify(art, scan: analysis)
        print("  verify pieces \(v.pieces)/\(r.elements) counters \(v.counters)/\(r.counters) overlap \(f(v.overlap * 100, 2))%")
    }
    if let debug {
        struct Dump: Codable { var art: Artwork; var raw: [[Vec2]] }
        let raw = analysis.elements.flatMap { [$0.outer] + $0.counters }.map { analysis.contours[$0].points }
        try JSONEncoder().encode(Dump(art: art, raw: raw)).write(to: URL(fileURLWithPath: debug))
    }
} catch { print("error: \(error.localizedDescription)"); exit(1) }
