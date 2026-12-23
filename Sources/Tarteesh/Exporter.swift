import AppKit
import ImageIO
import UniformTypeIdentifiers
import TarteeshCore

enum ExportFormat: String, Codable, CaseIterable, Identifiable {
    case svg, pdf, png
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var type: UTType { switch self { case .svg: return .svg; case .pdf: return .pdf; case .png: return .png } }
}

struct ExportSettings: Codable, Hashable {
    var format = ExportFormat.svg
    var svg = SVGOptions()
    var includeBackground = false
    var cropToArtwork = false
    /// Pixels across, for PNG. 0 follows the scan.
    var pngWidth = 0
    var pngDPI = 300.0
}

enum Exporter {
    static func frame(_ art: Artwork, crop: Bool) -> Box {
        if crop {
            var b = Box.empty
            for e in art.elements { b.add(e.bounds) }
            if !b.isEmpty { return Box(minX: b.minX.rounded(.down), minY: b.minY.rounded(.down), maxX: b.maxX.rounded(.up), maxY: b.maxY.rounded(.up)) }
        }
        return Box(minX: 0, minY: 0, maxX: art.width, maxY: art.height)
    }

    static func pngSize(_ art: Artwork, _ s: ExportSettings) -> (Int, Int) {
        let f = frame(art, crop: s.cropToArtwork)
        let w = s.pngWidth > 0 ? Double(s.pngWidth) : f.width
        return (max(1, Int(w.rounded())), max(1, Int((w * f.height / max(1, f.width)).rounded())))
    }

    static func write(_ art: Artwork, to url: URL, settings s: ExportSettings) throws {
        let name = url.deletingPathExtension().lastPathComponent
        switch s.format {
        case .svg:
            var o = s.svg
            o.includeBackground = s.includeBackground; o.cropToArtwork = s.cropToArtwork
            try SVGWriter.svg(art, options: o, title: name).write(to: url, atomically: true, encoding: .utf8)
        case .pdf:
            let f = frame(art, crop: s.cropToArtwork)
            let k = 72 / art.dpi
            var box = CGRect(x: 0, y: 0, width: f.width * k, height: f.height * k)
            guard let c = CGContext(url as CFURL, mediaBox: &box, [kCGPDFContextTitle: name, kCGPDFContextCreator: "Tarteesh"] as CFDictionary) else { throw CocoaError(.fileWriteUnknown) }
            c.beginPDFPage(nil)
            draw(art, in: c, frame: f, size: box.size, background: s.includeBackground)
            c.endPDFPage(); c.closePDF()
        case .png:
            let f = frame(art, crop: s.cropToArtwork)
            let (w, h) = pngSize(art, s)
            guard Double(w) * Double(h) <= 600_000_000, let c = Bitmap.context(w, h, alpha: true) else {
                throw TarteeshError.unreadable("\(w) × \(h) pixels is too large to draw. Choose a smaller width.")
            }
            draw(art, in: c, frame: f, size: CGSize(width: w, height: h), background: s.includeBackground)
            guard let i = c.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(d, i, [kCGImagePropertyDPIWidth: s.pngDPI, kCGImagePropertyDPIHeight: s.pngDPI] as CFDictionary)
            guard CGImageDestinationFinalize(d) else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    private static func draw(_ art: Artwork, in c: CGContext, frame f: Box, size: CGSize, background: Bool) {
        if background, let b = art.background { c.setFillColor(b.cgColor); c.fill(CGRect(origin: .zero, size: size)) }
        c.setShouldAntialias(true)
        c.translateBy(x: 0, y: size.height)
        c.scaleBy(x: size.width / f.width, y: -size.height / f.height)
        c.translateBy(x: -f.minX, y: -f.minY)
        for e in art.elements {
            c.addPath(e.cgPath); c.setFillColor(e.fill.cgColor); c.fillPath(using: .evenOdd)
        }
    }
}
