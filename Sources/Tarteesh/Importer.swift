import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import TarteeshCore

/// Enough to load the same picture again from the copy kept inside a project.
struct ImportRecipe: Codable, Hashable {
    var fileName: String
    var page = 0
    /// Resolution used to draw a PDF page.
    var renderDPI = 600.0
}

/// The untouched artwork, at full resolution, plus smaller copies for fast drawing when zoomed out.
final class SourceArt: @unchecked Sendable {
    let recipe: ImportRecipe
    let data: Data
    let image: CGImage
    let levels: [CGImage]
    let width: Int
    let height: Int
    let dpi: Double
    /// Set when the source was an SVG: its original paths, scaled to the working size.
    let importedPaths: [BezierPath]

    init(recipe: ImportRecipe, data: Data, image: CGImage, dpi: Double, importedPaths: [BezierPath] = []) {
        self.recipe = recipe; self.data = data; self.image = image; self.dpi = dpi; self.importedPaths = importedPaths
        width = image.width; height = image.height
        var l = [image]
        while let last = l.last, max(last.width, last.height) > 1400, let half = SourceArt.half(last) { l.append(half) }
        levels = l
    }

    private static func half(_ i: CGImage) -> CGImage? {
        let w = max(1, i.width / 2), h = max(1, i.height / 2)
        guard let c = Bitmap.context(w, h) else { return nil }
        c.interpolationQuality = .medium
        c.draw(i, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }

    /// Plain pixels for the engine.
    func pixels() throws -> SourceImage {
        var px = [UInt8](repeating: 255, count: width * height * 4)
        let ok = px.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: Bitmap.space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            c.interpolationQuality = .none
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw TarteeshError.unreadable("There was not enough memory to read this image.") }
        for i in 0..<(width * height) { px[i * 4 + 3] = 255 }
        return SourceImage(width: width, height: height, rgba: px)
    }
}

enum Bitmap {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!
    static func context(_ w: Int, _ h: Int, alpha: Bool = false) -> CGContext? {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                  bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : CGImageAlphaInfo.noneSkipLast).rawValue)
    }
}

/// A file that has been opened but may still need a page chosen.
struct PendingImport {
    enum Kind { case raster(CGImageSource), pdf(PDFDocument), svg }
    let url: URL
    let data: Data
    let kind: Kind
    var pageCount: Int {
        switch kind {
        case .raster(let s): return max(1, CGImageSourceGetCount(s))
        case .pdf(let d): return d.pageCount
        case .svg: return 1
        }
    }
    func thumbnail(_ page: Int, size: CGFloat) -> NSImage? {
        switch kind {
        case .raster(let s):
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: size * 2, kCGImageSourceCreateThumbnailWithTransform: true]
            guard let i = CGImageSourceCreateThumbnailAtIndex(s, page, o as CFDictionary) else { return nil }
            return NSImage(cgImage: i, size: NSSize(width: i.width / 2, height: i.height / 2))
        case .pdf(let d): return d.page(at: page)?.thumbnail(of: NSSize(width: size * 2, height: size * 2), for: .cropBox)
        case .svg: return nil
        }
    }
}

enum Importer {
    static let types: [UTType] = [.tiff, .png, .jpeg, .pdf, .svg, .heic, .bmp]
    /// Beyond this a PDF page is drawn at a lower resolution to stay within memory.
    static let maxPixels = 220_000_000.0

    static func open(_ url: URL) throws -> PendingImport {
        let data = try Data(contentsOf: url)
        return try open(data, name: url.lastPathComponent, url: url)
    }

    static func open(_ data: Data, name: String, url: URL) throws -> PendingImport {
        let ext = (name as NSString).pathExtension.lowercased()
        if ext == "svg" { return PendingImport(url: url, data: data, kind: .svg) }
        if ext == "pdf" || data.prefix(5) == Data("%PDF-".utf8) {
            guard let d = PDFDocument(data: data), d.pageCount > 0 else { throw TarteeshError.unreadable("This PDF could not be opened.") }
            if d.isLocked { throw TarteeshError.unreadable("This PDF is password protected. Unlock it in Preview first.") }
            return PendingImport(url: url, data: data, kind: .pdf(d))
        }
        guard let s = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(s) > 0 else {
            throw TarteeshError.unreadable("“\(name)” is not an image Tarteesh can open. Use TIFF, PNG, JPEG, PDF or SVG.")
        }
        return PendingImport(url: url, data: data, kind: .raster(s))
    }

    /// Resolution of the scan inside a PDF page, so it is read back pixel for pixel.
    static func nativeDPI(_ page: PDFPage) -> Double? {
        guard let ref = page.pageRef, let dict = ref.dictionary else { return nil }
        let box = ref.getBoxRect(.cropBox)
        var res: CGPDFDictionaryRef?, xo: CGPDFDictionaryRef?
        guard box.width > 0, CGPDFDictionaryGetDictionary(dict, "Resources", &res), let res, CGPDFDictionaryGetDictionary(res, "XObject", &xo), let xo else { return nil }
        var best = 0.0
        CGPDFDictionaryApplyBlock(xo, { _, object, _ in
            var stream: CGPDFStreamRef?
            guard CGPDFObjectGetValue(object, .stream, &stream), let stream, let d = CGPDFStreamGetDictionary(stream) else { return true }
            var name: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(d, "Subtype", &name), let name, String(cString: name) == "Image" else { return true }
            var w: CGPDFInteger = 0, h: CGPDFInteger = 0
            guard CGPDFDictionaryGetInteger(d, "Width", &w), CGPDFDictionaryGetInteger(d, "Height", &h) else { return true }
            let a = Double(w) / Double(box.width) * 72.0, b = Double(h) / Double(box.height) * 72.0
            // Only a picture that fills the page in both directions gives a usable resolution.
            if abs(a - b) < 0.03 * max(a, b) { best = max(best, (a + b) / 2) }
            return true
        }, nil)
        return best > 0 ? best : nil
    }

    static func load(_ p: PendingImport, page: Int, renderDPI: Double? = nil) throws -> SourceArt {
        var recipe = ImportRecipe(fileName: p.url.lastPathComponent, page: page)
        switch p.kind {
        case .svg:
            let paths = try SVGReader.read(p.data)
            let scale = 4200 / max(paths.width, paths.height, 1e-6)
            let w = max(8, Int((paths.width * scale).rounded(.up))), h = max(8, Int((paths.height * scale).rounded(.up)))
            func m(_ v: Vec2) -> Vec2 { v * scale }
            let scaled = paths.paths.map { b in BezierPath(nodes: b.nodes.map { Node(point: m($0.point), handleIn: m($0.handleIn), handleOut: m($0.handleOut), kind: $0.kind) }) }
            guard let c = Bitmap.context(w, h) else { throw TarteeshError.unreadable("There was not enough memory for this file.") }
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
            let path = CGMutablePath()
            for s in scaled { s.add(to: path) }
            c.addPath(path); c.setFillColor(CGColor(gray: 0, alpha: 1)); c.fillPath(using: .evenOdd)
            guard let i = c.makeImage() else { throw TarteeshError.unreadable("This SVG could not be drawn.") }
            return SourceArt(recipe: recipe, data: p.data, image: i, dpi: 96 * scale, importedPaths: scaled)

        case .pdf(let d):
            guard let pg = d.page(at: page), let ref = pg.pageRef else { throw TarteeshError.unreadable("That page could not be read.") }
            let box = ref.getBoxRect(.cropBox)
            let turned = pg.rotation % 180 != 0
            let size = turned ? CGSize(width: box.height, height: box.width) : box.size
            var dpi = renderDPI ?? nativeDPI(pg) ?? 600
            if renderDPI == nil { dpi = max(300, min(2400, dpi)) }
            let area = Double(size.width) * Double(size.height) / 5184.0 * dpi * dpi
            if area > maxPixels { dpi *= (maxPixels / area).squareRoot() }
            recipe.renderDPI = dpi
            let w = max(1, Int((size.width * dpi / 72).rounded())), h = max(1, Int((size.height * dpi / 72).rounded()))
            guard let c = Bitmap.context(w, h) else { throw TarteeshError.unreadable("There was not enough memory for this page.") }
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
            c.interpolationQuality = .high
            c.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
            pg.draw(with: .cropBox, to: c)
            guard let i = c.makeImage() else { throw TarteeshError.unreadable("That page could not be drawn.") }
            return SourceArt(recipe: recipe, data: p.data, image: i, dpi: dpi)

        case .raster(let s):
            let props = CGImageSourceCopyPropertiesAtIndex(s, page, nil) as? [CFString: Any] ?? [:]
            let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
            let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0, ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let raw: CGImage?
            if orientation == 1 {
                raw = CGImageSourceCreateImageAtIndex(s, page, nil)
            } else {
                let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: max(pw, ph, 1)]
                raw = CGImageSourceCreateThumbnailAtIndex(s, page, o as CFDictionary)
            }
            guard let raw, let c = Bitmap.context(raw.width, raw.height) else { throw TarteeshError.unreadable("This image could not be decoded.") }
            // One plain 8-bit sRGB copy on white, so every later step sees the same pixels.
            c.interpolationQuality = .none
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
            c.draw(raw, in: CGRect(x: 0, y: 0, width: raw.width, height: raw.height))
            guard let i = c.makeImage() else { throw TarteeshError.unreadable("There was not enough memory for this image.") }
            let stated = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
            return SourceArt(recipe: recipe, data: p.data, image: i, dpi: stated > 30 ? stated : 300)
        }
    }
}
