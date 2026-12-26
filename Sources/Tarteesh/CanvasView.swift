import AppKit
import Combine
import SwiftUI
import TarteeshCore

/// The artwork canvas. Image space is source pixels with y pointing down.
final class CanvasView: NSView {
    let model: Workspace
    private var bag: Set<AnyCancellable> = []

    // Viewport: view point = image point × scale + origin
    private(set) var scale = 1.0
    private var origin = CGPoint.zero
    private var splitAt = 0.5
    private var needsFit = true

    private enum Drag {
        case none
        case pan(last: CGPoint)
        case split
        case marquee(from: CGPoint, to: CGPoint, additive: Bool)
        case nodes(refs: [NodeRef], last: Vec2, before: DocState, moved: Bool)
        case handle(ref: NodeRef, outgoing: Bool, before: DocState, moved: Bool)
        case brush([DetailStroke])
        case area(from: Vec2, to: Vec2)
    }
    private var drag = Drag.none
    private var spaceDown = false
    private var mouse: CGPoint?
    private var pinchScale = 1.0

    init(model: Workspace) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        model.canvas = self
        model.changed.receive(on: DispatchQueue.main).sink { [weak self] in
            guard let self else { return }
            self.needsDisplay = true
            self.window?.invalidateCursorRects(for: self)
        }.store(in: &bag)
        registerForDraggedTypes([.fileURL])
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Artwork canvas")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Viewport

    private var sideBySide: Bool { model.view.mode == .sideBySide }
    private var paneWidth: CGFloat { sideBySide ? (bounds.width / 2).rounded(.down) : bounds.width }

    override func setFrameSize(_ s: NSSize) {
        let old = bounds.size
        super.setFrameSize(s)
        if needsFit { fit() } else if old.width > 0 { origin.x += (s.width - old.width) / 2; origin.y += (s.height - old.height) / 2 }
        needsDisplay = true
    }

    func fit() {
        guard let s = model.source, paneWidth > 40, bounds.height > 40 else { needsFit = true; return }
        needsFit = false
        window?.makeFirstResponder(self)
        show(Box(minX: 0, minY: 0, maxX: Double(s.width), maxY: Double(s.height)), margin: 28)
    }
    func reveal(_ b: Box) { show(b.insetBy(-max(12, max(b.width, b.height) * 0.12)), margin: 40, maxScale: 24) }

    private func show(_ b: Box, margin: CGFloat, maxScale: Double = 16) {
        guard !b.isEmpty, b.width > 0, b.height > 0 else { return }
        let k = min((paneWidth - margin * 2) / b.width, (bounds.height - margin * 2) / b.height, maxScale)
        scale = max(0.01, k)
        origin = CGPoint(x: paneWidth / 2 - b.center.x * scale, y: bounds.height / 2 - b.center.y * scale)
        viewportChanged()
    }

    func zoom(to s: Double, around p: CGPoint? = nil) {
        let c = p ?? CGPoint(x: paneWidth / 2, y: bounds.height / 2)
        let k = max(0.01, min(80, s))
        let i = CGPoint(x: (c.x - origin.x) / scale, y: (c.y - origin.y) / scale)
        origin = CGPoint(x: c.x - i.x * k, y: c.y - i.y * k)
        scale = k
        viewportChanged()
    }
    func zoom(by f: Double) { zoom(to: scale * f) }

    private func viewportChanged() {
        if abs(model.zoom - scale) > 1e-9 { model.zoom = scale }
        needsDisplay = true
    }

    /// Point within its pane; in side-by-side mode both halves share one viewport.
    private func pane(_ p: CGPoint) -> CGPoint { sideBySide && p.x > paneWidth ? CGPoint(x: p.x - paneWidth, y: p.y) : p }
    private func image(_ p: CGPoint) -> Vec2 { let q = pane(p); return Vec2((q.x - origin.x) / scale, (q.y - origin.y) / scale) }
    private func screen(_ v: Vec2) -> CGPoint { CGPoint(x: v.x * scale + origin.x, y: v.y * scale + origin.y) }

    // MARK: Drawing

    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(Theme.canvas.cgColor); c.fill(bounds)
        guard let src = model.source, let doc = model.doc else { return }
        let v = model.view
        let full = bounds
        switch v.mode {
        case .original:
            drawPane(c, full, 0, src, doc, refined: false); badge(c, "Original", full)
        case .refined:
            drawPane(c, full, 0, src, doc, refined: true); badge(c, refinedLabel(doc), full)
        case .overlay:
            drawOverlay(c, full, src, doc); badge(c, "Overlay", full)
        case .split:
            let x = (bounds.width * splitAt).rounded()
            let l = CGRect(x: 0, y: 0, width: x, height: full.height), r = CGRect(x: x, y: 0, width: full.width - x, height: full.height)
            drawPane(c, l, 0, src, doc, refined: false); drawPane(c, r, 0, src, doc, refined: true)
            badge(c, "Original", l); badge(c, refinedLabel(doc), r)
            c.setFillColor(Theme.gold.cgColor); c.fill(CGRect(x: x - 0.75, y: 0, width: 1.5, height: full.height))
            let k = CGRect(x: x - 11, y: full.midY - 11, width: 22, height: 22)
            c.fillEllipse(in: k)
            c.setStrokeColor(Theme.canvas.cgColor); c.setLineWidth(1.6); c.setLineCap(.round)
            for d in [-1.0, 1.0] {
                c.move(to: CGPoint(x: x + d * 2.5, y: full.midY - 4)); c.addLine(to: CGPoint(x: x + d * 6.5, y: full.midY)); c.addLine(to: CGPoint(x: x + d * 2.5, y: full.midY + 4))
            }
            c.strokePath()
        case .sideBySide:
            let w = paneWidth
            let l = CGRect(x: 0, y: 0, width: w, height: full.height), r = CGRect(x: w, y: 0, width: full.width - w, height: full.height)
            drawPane(c, l, 0, src, doc, refined: false); drawPane(c, r, w, src, doc, refined: true)
            badge(c, "Original", l); badge(c, refinedLabel(doc), r)
            c.setFillColor(Theme.line.cgColor); c.fill(CGRect(x: w - 0.5, y: 0, width: 1, height: full.height))
        }
        drawTransient(c)
        if v.loupe { drawLoupe(c, src, doc) }
    }

    private func page(_ s: SourceArt) -> CGRect { CGRect(x: origin.x, y: origin.y, width: Double(s.width) * scale, height: Double(s.height) * scale) }

    private func drawPane(_ c: CGContext, _ clip: CGRect, _ dx: CGFloat, _ s: SourceArt, _ d: DocState, refined: Bool) {
        c.saveGState(); defer { c.restoreGState() }
        c.clip(to: clip)
        c.translateBy(x: dx, y: 0)
        let visible = clip.offsetBy(dx: -dx, dy: 0)
        if refined {
            paper(c, page(s), d)
            drawArt(c, d, visible, alpha: 1)
            if model.view.shiftMap { drawShift(c, d, visible) }
            if model.view.removedSpecks { drawSpecks(c, d, visible) }
            drawGrid(c, visible, s)
            drawAnchors(c, d, visible)
        } else {
            drawScan(c, s, visible, alpha: 1)
            drawGrid(c, visible, s)
            if model.view.scanPoints { drawScanPoints(c, s, visible) }
        }
        drawRegion(c, d, s)
    }

    private func drawOverlay(_ c: CGContext, _ clip: CGRect, _ s: SourceArt, _ d: DocState) {
        c.saveGState(); defer { c.restoreGState() }
        c.clip(to: clip)
        drawScan(c, s, clip, alpha: 1)
        // Wash the scan back so the refined edge reads clearly over it.
        c.setFillColor(CGColor(gray: 1, alpha: 1 - model.view.overlayOpacity)); c.fill(page(s))
        drawArt(c, d, clip, alpha: 0.28, tint: Theme.path.cgColor)
        if model.view.shiftMap { drawShift(c, d, clip) }
        if model.view.removedSpecks { drawSpecks(c, d, clip) }
        drawGrid(c, clip, s)
        drawAnchors(c, d, clip, forceOutline: true)
        drawRegion(c, d, s)
    }

    private func paper(_ c: CGContext, _ r: CGRect, _ d: DocState) {
        if let b = d.art.background { c.setFillColor(b.cgColor); c.fill(r); return }
        c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r)
        guard model.view.checkerboard else { return }
        let v = r.intersection(bounds)
        guard !v.isNull else { return }
        c.saveGState(); c.clip(to: v); c.setFillColor(CGColor(gray: 0.86, alpha: 1))
        let q: CGFloat = 9
        var rects: [CGRect] = []
        for j in Int((v.minY / q).rounded(.down))...Int(v.maxY / q) { for i in Int((v.minX / q).rounded(.down))...Int(v.maxX / q) where (i + j) % 2 == 0 {
            rects.append(CGRect(x: CGFloat(i) * q, y: CGFloat(j) * q, width: q, height: q))
        } }
        c.fill(rects); c.restoreGState()
    }

    private func drawScan(_ c: CGContext, _ s: SourceArt, _ clip: CGRect, alpha: CGFloat) {
        let backing = Double(window?.backingScaleFactor ?? 2)
        // Smallest copy that still has a pixel for every screen pixel.
        var level = 0
        while level + 1 < s.levels.count, Double(s.levels[level + 1].width) >= Double(s.width) * scale * backing { level += 1 }
        let im = s.levels[level]
        let fx = Double(im.width) / Double(s.width), fy = Double(im.height) / Double(s.height)
        let v = clip.intersection(page(s))
        guard !v.isNull, v.width > 0, v.height > 0 else { return }
        let x0 = max(0, ((v.minX - origin.x) / scale * fx).rounded(.down)), y0 = max(0, ((v.minY - origin.y) / scale * fy).rounded(.down))
        let x1 = min(Double(im.width), ((v.maxX - origin.x) / scale * fx).rounded(.up)), y1 = min(Double(im.height), ((v.maxY - origin.y) / scale * fy).rounded(.up))
        guard x1 > x0, y1 > y0, let part = im.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else { return }
        let r = CGRect(x: origin.x + x0 / fx * scale, y: origin.y + y0 / fy * scale, width: (x1 - x0) / fx * scale, height: (y1 - y0) / fy * scale)
        c.saveGState()
        c.setAlpha(alpha)
        // Show real pixels when zoomed in.
        c.interpolationQuality = scale * backing > 2.5 ? .none : .medium
        c.translateBy(x: r.minX, y: r.maxY); c.scaleBy(x: 1, y: -1)
        c.draw(part, in: CGRect(origin: .zero, size: r.size))
        c.restoreGState()
    }

    private func toView(_ c: CGContext) { c.translateBy(x: origin.x, y: origin.y); c.scaleBy(x: scale, y: scale) }
    private func inImage(_ r: CGRect) -> Box {
        Box(minX: (r.minX - origin.x) / scale, minY: (r.minY - origin.y) / scale, maxX: (r.maxX - origin.x) / scale, maxY: (r.maxY - origin.y) / scale)
    }
    private func overlaps(_ a: Box, _ b: Box) -> Bool { a.minX <= b.maxX && a.maxX >= b.minX && a.minY <= b.maxY && a.maxY >= b.minY }

    private func drawArt(_ c: CGContext, _ d: DocState, _ clip: CGRect, alpha: CGFloat, tint: CGColor? = nil) {
        let b = inImage(clip)
        c.saveGState(); toView(c)
        for e in d.art.elements where overlaps(e.bounds, b) {
            c.addPath(model.path(e))
            c.setFillColor(tint?.copy(alpha: alpha) ?? e.fill.cgColor)
            c.fillPath(using: .evenOdd)
        }
        c.restoreGState()
    }

    private func drawShift(_ c: CGContext, _ d: DocState, _ clip: CGRect) {
        let b = inImage(clip)
        let top = max(0.8, d.report.maxShift)
        c.saveGState(); toView(c); c.setLineWidth(3 / scale); c.setLineCap(.round)
        for e in d.art.elements where overlaps(e.bounds, b) {
            guard let sh = d.shifts[e.id], sh.count == e.paths.count else { continue }
            for (p, s) in zip(e.paths, sh) where s.count == p.nodes.count {
                for i in 0..<s.count {
                    let t = CGFloat(min(1, s[i] / top))
                    c.setStrokeColor(NSColor(calibratedHue: 0.45 - 0.45 * t, saturation: 0.85, brightness: 0.92, alpha: 1).cgColor)
                    let q = p.segment(i)
                    c.move(to: q.p0.cg); c.addCurve(to: q.p3.cg, control1: q.c1.cg, control2: q.c2.cg); c.strokePath()
                }
            }
        }
        c.restoreGState()
    }

    private func drawSpecks(_ c: CGContext, _ d: DocState, _ clip: CGRect) {
        guard let a = model.analysis else { return }
        let b = inImage(clip)
        c.saveGState(); c.setStrokeColor(Theme.removed.cgColor); c.setLineWidth(1.4)
        for s in a.specks where !d.restored.contains(s.id) && overlaps(s.bounds, b) {
            let r = CGRect(x: s.bounds.minX * scale + origin.x, y: s.bounds.minY * scale + origin.y, width: s.bounds.width * scale, height: s.bounds.height * scale)
            c.strokeEllipse(in: r.insetBy(dx: -4, dy: -4))
        }
        c.restoreGState()
    }

    private func drawRegion(_ c: CGContext, _ d: DocState, _ s: SourceArt) {
        guard let r = d.region else { return }
        let a = screen(Vec2(r.minX, r.minY)), b = screen(Vec2(r.maxX, r.maxY))
        c.setStrokeColor(Theme.gold.cgColor); c.setLineWidth(1); c.setLineDash(phase: 0, lengths: [6, 4])
        c.stroke(CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)); c.setLineDash(phase: 0, lengths: [])
    }

    private func drawGrid(_ c: CGContext, _ clip: CGRect, _ s: SourceArt) {
        guard model.view.grid else { return }
        let v = clip.intersection(page(s))
        guard !v.isNull else { return }
        // Pixel grid up close, a coarser one from further out.
        var stepPx = 1.0
        for k in [1.0, 10, 50, 100, 500, 1000] where k * scale >= 7 { stepPx = k; break }
        if stepPx * scale < 7 { return }
        c.saveGState(); c.clip(to: v); c.setLineWidth(0.5); c.setStrokeColor(CGColor(gray: 0.5, alpha: 0.38))
        var x = (((v.minX - origin.x) / scale / stepPx).rounded(.down)) * stepPx
        while x * scale + origin.x <= v.maxX { let q = x * scale + origin.x; c.move(to: CGPoint(x: q, y: v.minY)); c.addLine(to: CGPoint(x: q, y: v.maxY)); x += stepPx }
        var y = (((v.minY - origin.y) / scale / stepPx).rounded(.down)) * stepPx
        while y * scale + origin.y <= v.maxY { let q = y * scale + origin.y; c.move(to: CGPoint(x: v.minX, y: q)); c.addLine(to: CGPoint(x: v.maxX, y: q)); y += stepPx }
        c.strokePath(); c.restoreGState()
    }

    /// The scan's own edge points, to compare with the refined anchors.
    private func drawScanPoints(_ c: CGContext, _ s: SourceArt, _ clip: CGRect) {
        c.saveGState(); defer { c.restoreGState() }
        c.setFillColor(Theme.removed.cgColor); c.setStrokeColor(Theme.removed.withAlphaComponent(0.8).cgColor); c.setLineWidth(1)
        let b = inImage(clip)
        let r: CGFloat = scale > 3 ? 2 : (scale > 0.8 ? 1.3 : 0.8)
        var dots: [CGRect] = []
        if !s.importedPaths.isEmpty {
            for p in s.importedPaths { for n in p.nodes where b.contains(n.point) { let q = screen(n.point); dots.append(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) } }
        } else if let a = model.analysis {
            for e in a.elements where overlaps(e.bounds, b) { for k in [e.outer] + e.counters {
                for p in a.contours[k].points where b.contains(p) { let q = screen(p); dots.append(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r)) }
                if dots.count > 60_000 { break }
            } }
        }
        c.fill(dots)
    }

    /// Path outlines, anchors and handles. The marker shape shows the anchor type:
    /// ring = symmetrical, circle = smooth, square = corner, diamond = cusp.
    private func drawAnchors(_ c: CGContext, _ d: DocState, _ clip: CGRect, forceOutline: Bool = false) {
        let b = inImage(clip)
        let near = d.art.elements.filter { overlaps($0.bounds, b) }
        let v = model.view
        let editing = [.node, .addNode, .removeNode].contains(model.tool)
        c.saveGState(); defer { c.restoreGState() }

        let outlined = near.filter { v.outlines || forceOutline || model.selection.contains($0.id) }
        c.saveGState(); toView(c)
        for e in outlined { c.addPath(model.path(e)) }
        c.setStrokeColor(Theme.path.cgColor); c.setLineWidth(1.1 / scale); c.strokePath()
        for e in near where model.selection.contains(e.id) { c.addPath(model.path(e)) }
        c.setStrokeColor(Theme.gold.cgColor); c.setLineWidth(2 / scale); c.strokePath()
        c.restoreGState()

        // From far out, showing every anchor would bury the artwork, so only the selection keeps them.
        let crowded = near.reduce(0) { $0 + $1.nodeCount } > 9000 || far(d)
        let list = near.filter { model.selection.contains($0.id) || (v.anchors && !crowded) || (editing && !crowded) }
        guard !list.isEmpty else { return }
        let wide = clip.insetBy(dx: -200, dy: -200)
        let lines = CGMutablePath(), knobs = CGMutablePath()
        let open = CGMutablePath(), picked = CGMutablePath(), rings = CGMutablePath(), extrema = CGMutablePath(), between = CGMutablePath()
        let r: CGFloat = scale > 0.7 ? 3.4 : 2.4
        for e in list {
            let selected = model.selection.contains(e.id)
            let showHandles = v.handles && (selected || scale * d.report.penWidth > 16)
            for (pi, p) in e.paths.enumerated() { for (ni, n) in p.nodes.enumerated() {
                let q = screen(n.point)
                guard wide.contains(q) else { continue }
                if showHandles {
                    for h in [n.handleIn, n.handleOut] where h != n.point {
                        let k = screen(h)
                        lines.move(to: q); lines.addLine(to: k)
                        knobs.addEllipse(in: CGRect(x: k.x - 2, y: k.y - 2, width: 4, height: 4))
                    }
                }
                let on = model.nodes.contains(NodeRef(element: e.id, path: pi, node: ni))
                var target = on ? picked : open
                if !on, n.kind.isSmooth, v.extrema || v.between {
                    if p.extremum(at: ni) != nil { if v.extrema { target = extrema } } else if v.between, n.tip != true { target = between }
                }
                switch n.kind {
                case .symmetric:
                    target.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
                    rings.addEllipse(in: CGRect(x: q.x - r - 2.2, y: q.y - r - 2.2, width: 2 * r + 4.4, height: 2 * r + 4.4))
                case .smooth: target.addEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
                case .corner: target.addRect(CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
                case .cusp:
                    let k = r * 1.45
                    target.move(to: CGPoint(x: q.x, y: q.y - k)); target.addLine(to: CGPoint(x: q.x + k, y: q.y)); target.addLine(to: CGPoint(x: q.x, y: q.y + k)); target.addLine(to: CGPoint(x: q.x - k, y: q.y)); target.closeSubpath()
                }
            } }
        }
        c.addPath(lines); c.setStrokeColor(Theme.path.withAlphaComponent(0.75).cgColor); c.setLineWidth(0.9); c.strokePath()
        c.addPath(knobs); c.setFillColor(Theme.path.cgColor); c.fillPath()
        c.addPath(rings); c.setStrokeColor(Theme.path.withAlphaComponent(0.6).cgColor); c.setLineWidth(0.9); c.strokePath()
        c.addPath(open); c.setFillColor(CGColor(gray: 1, alpha: 1)); c.setStrokeColor(Theme.path.cgColor); c.setLineWidth(1.3); c.drawPath(using: .fillStroke)
        for (marks, colour) in [(extrema, Theme.extremum), (between, Theme.between)] {
            c.addPath(marks); c.setFillColor(colour.cgColor); c.setStrokeColor(CGColor(gray: 1, alpha: 1)); c.setLineWidth(1.2); c.drawPath(using: .fillStroke)
        }
        c.addPath(picked); c.setFillColor(Theme.path.cgColor); c.setStrokeColor(CGColor(gray: 1, alpha: 1)); c.setLineWidth(1.2); c.drawPath(using: .fillStroke)
    }

    private func far(_ d: DocState) -> Bool { scale * max(6, d.report.penWidth) < 12 }
    private func refinedLabel(_ d: DocState) -> String { model.view.anchors && far(d) && model.selection.isEmpty ? "Refined, zoom in for anchors" : "Refined" }

    private func drawTransient(_ c: CGContext) {
        switch drag {
        case .marquee(let a, let b, _):
            let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            c.setFillColor(Theme.gold.withAlphaComponent(0.12).cgColor); c.fill(r); c.setStrokeColor(Theme.gold.cgColor); c.setLineWidth(1); c.stroke(r)
        case .area(let a, let b):
            let p = screen(a), q = screen(b)
            let r = CGRect(x: min(p.x, q.x), y: min(p.y, q.y), width: abs(p.x - q.x), height: abs(p.y - q.y))
            c.setFillColor(Theme.gold.withAlphaComponent(0.10).cgColor); c.fill(r); c.setStrokeColor(Theme.gold.cgColor); c.setLineWidth(1.2); c.stroke(r)
        default: break
        }
        guard model.tool == .protect || model.tool == .refine, let d = model.doc else { return }
        var all = d.strokes
        if case .brush(let s) = drag { all += s }
        for s in all {
            let q = screen(s.center), r = s.radius * scale
            c.setFillColor((s.strength < 0 ? Theme.path : Theme.gold).withAlphaComponent(0.10).cgColor)
            c.fillEllipse(in: CGRect(x: q.x - r, y: q.y - r, width: 2 * r, height: 2 * r))
        }
        if let m = mouse {
            let r = model.brushRadius * scale
            c.setStrokeColor((model.tool == .protect ? Theme.path : Theme.gold).cgColor); c.setLineWidth(1.5)
            c.strokeEllipse(in: CGRect(x: m.x - r, y: m.y - r, width: 2 * r, height: 2 * r))
        }
    }

    /// Two magnified windows on the same spot: the scan above, the refined edge below.
    private func drawLoupe(_ c: CGContext, _ s: SourceArt, _ d: DocState) {
        guard let m = mouse else { return }
        let at = image(m)
        let side: CGFloat = 168, k = max(8, scale * 4)
        let x: CGFloat = m.x < 230 && m.y > bounds.height - side * 2 - 60 ? bounds.width - side - 16 : 16
        let boxes = [CGRect(x: x, y: bounds.height - side * 2 - 26, width: side, height: side), CGRect(x: x, y: bounds.height - side - 16, width: side, height: side)]
        let keepScale = scale, keepOrigin = origin
        for (i, r) in boxes.enumerated() {
            c.saveGState(); c.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); c.clip()
            scale = k; origin = CGPoint(x: r.midX - at.x * k, y: r.midY - at.y * k)
            c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(r)
            if i == 0 { drawScan(c, s, r, alpha: 1) } else {
                drawArt(c, d, r, alpha: 1)
            }
            c.setStrokeColor(Theme.gold.withAlphaComponent(0.8).cgColor); c.setLineWidth(0.8)
            c.move(to: CGPoint(x: r.midX - 6, y: r.midY)); c.addLine(to: CGPoint(x: r.midX + 6, y: r.midY)); c.move(to: CGPoint(x: r.midX, y: r.midY - 6)); c.addLine(to: CGPoint(x: r.midX, y: r.midY + 6)); c.strokePath()
            c.restoreGState()
            c.addPath(CGPath(roundedRect: r, cornerWidth: 8, cornerHeight: 8, transform: nil)); c.setStrokeColor(Theme.gold.cgColor); c.setLineWidth(1.5); c.strokePath()
            scale = keepScale; origin = keepOrigin
            badge(c, i == 0 ? "Before" : "After", r, inset: 7)
        }
    }

    private func badge(_ c: CGContext, _ s: String, _ r: CGRect, inset: CGFloat = 12) {
        guard r.width > 90 else { return }
        let t = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: Theme.text])
        let z = t.size()
        let b = CGRect(x: r.minX + inset, y: r.minY + inset, width: z.width + 16, height: z.height + 7)
        c.addPath(CGPath(roundedRect: b, cornerWidth: b.height / 2, cornerHeight: b.height / 2, transform: nil))
        c.setFillColor(Theme.panel.withAlphaComponent(0.88).cgColor); c.fillPath()
        t.draw(at: CGPoint(x: b.minX + 8, y: b.minY + 3.5))
    }

    // MARK: Hit testing

    private func element(at p: CGPoint) -> Element? {
        guard let d = model.doc else { return nil }
        let q = image(p), slack = 4 / scale
        // Small marks first, so a dot on top of a long stroke can still be picked.
        let near = d.art.elements.filter { $0.bounds.insetBy(-slack).contains(q) }.sorted { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        return near.first { $0.contains(q) } ?? near.first { e in e.paths.contains { $0.nearest(to: q, within: slack) != nil } }
    }

    private enum Hit { case node(NodeRef), handle(NodeRef, outgoing: Bool) }

    private func nodeHit(at p: CGPoint) -> Hit? {
        guard let d = model.doc else { return nil }
        let q = pane(p), i = image(p), pad = 220 / scale
        var best: (Double, Hit)?
        func offer(_ v: Vec2, _ h: Hit, _ bias: Double) {
            let s = screen(v), e = Double(hypot(s.x - q.x, s.y - q.y)) + bias
            if e < 8, e < best?.0 ?? .infinity { best = (e, h) }
        }
        for e in d.art.elements where e.bounds.insetBy(-pad).contains(i) {
            let selected = model.selection.contains(e.id)
            for (pi, path) in e.paths.enumerated() { for (ni, n) in path.nodes.enumerated() {
                let r = NodeRef(element: e.id, path: pi, node: ni)
                offer(n.point, .node(r), 0)
                if model.view.handles && (selected || scale * d.report.penWidth > 16) {
                    if n.hasHandleIn { offer(n.handleIn, .handle(r, outgoing: false), 1) }
                    if n.hasHandleOut { offer(n.handleOut, .handle(r, outgoing: true), 1) }
                }
            } }
        }
        return best?.1
    }

    private func segmentHit(at p: CGPoint) -> (element: Int, path: Int, segment: Int, t: Double)? {
        guard let d = model.doc else { return nil }
        let i = image(p)
        var best: (Int, Int, Int, Double)?, limit = 8 / scale
        for e in d.art.elements where e.bounds.insetBy(-limit).contains(i) {
            for (k, path) in e.paths.enumerated() { if let h = path.nearest(to: i, within: limit) { limit = h.distance; best = (e.id, k, h.segment, h.t) } }
        }
        return best.map { (element: $0.0, path: $0.1, segment: $0.2, t: $0.3) }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { mouse = convert(e.locationInWindow, from: nil); if model.view.loupe || model.tool == .protect || model.tool == .refine { needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { mouse = nil; needsDisplay = true }

    override func resetCursorRects() {
        let c: NSCursor
        switch model.tool {
        case _ where spaceDown: c = .openHand
        case .hand: c = .openHand
        case .addNode, .removeNode, .workArea, .zoom, .protect, .refine: c = .crosshair
        default: c = .arrow
        }
        addCursorRect(bounds, cursor: c)
        if model.view.mode == .split { addCursorRect(CGRect(x: bounds.width * splitAt - 11, y: bounds.midY - 11, width: 22, height: 22), cursor: .resizeLeftRight) }
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        guard let doc = model.doc else { return }
        let p = convert(e.locationInWindow, from: nil)
        let shift = e.modifierFlags.contains(.shift), option = e.modifierFlags.contains(.option)
        if model.view.mode == .split, abs(p.x - bounds.width * splitAt) < 12, abs(p.y - bounds.midY) < 14 { drag = .split; return }
        if spaceDown || model.tool == .hand { drag = .pan(last: p); NSCursor.closedHand.set(); return }

        switch model.tool {
        case .select:
            if model.view.removedSpecks, model.restoreSpeck(at: image(p), reach: 6 / scale) { return }
            if let hit = element(at: p) {
                if e.clickCount == 2 { model.selection = [hit.id]; reveal(hit.bounds); return }
                if shift { if model.selection.contains(hit.id) { model.selection.remove(hit.id) } else { model.selection.insert(hit.id) } } else { model.selection = [hit.id] }
                model.nodes = []
            } else { drag = .marquee(from: p, to: p, additive: shift) }
        case .node:
            switch nodeHit(at: p) {
            case .node(let r):
                if e.clickCount == 2, let d = model.doc, let i = d.art.index(of: r.element) {
                    model.nodes = [r]
                    model.convertSelected(to: d.art.elements[i].paths[r.path].nodes[r.node].kind.isSmooth ? .corner : .smooth)
                    return
                }
                if shift { if model.nodes.contains(r) { model.nodes.remove(r) } else { model.nodes.insert(r) } } else if !model.nodes.contains(r) { model.nodes = [r] }
                model.selection = Set(model.nodes.map { $0.element })
                drag = .nodes(refs: Array(model.nodes), last: image(p), before: doc, moved: false)
            case .handle(let r, let out):
                model.nodes = [r]; model.selection = [r.element]
                drag = .handle(ref: r, outgoing: out, before: doc, moved: false)
            case nil:
                // A double-click on the line itself adds an anchor there.
                if e.clickCount == 2, addAnchor(at: p) { return }
                if let hit = element(at: p) { if !shift { model.nodes = [] }; model.selection = shift ? model.selection.union([hit.id]) : [hit.id] }
                drag = .marquee(from: p, to: p, additive: shift)
            }
        case .addNode: addAnchor(at: p)
        case .removeNode:
            if case .node(let r)? = nodeHit(at: p) { model.nodes = [r]; model.selection = [r.element]; model.deleteSelection() }
        case .zoom:
            zoom(to: scale * (option ? 0.5 : 2), around: pane(p))
        case .protect, .refine:
            drag = .brush([stamp(p)]); needsDisplay = true
        case .workArea:
            drag = .area(from: image(p), to: image(p))
        case .hand: break
        }
    }

    /// Adds an anchor where the pointer meets an outline. The curve keeps its shape.
    @discardableResult
    private func addAnchor(at p: CGPoint) -> Bool {
        guard let h = segmentHit(at: p) else { return false }
        var made: Int?
        model.edit("Add Anchor") { d in
            guard let i = d.art.index(of: h.element) else { return }
            made = d.art.elements[i].paths[h.path].insertNode(segment: h.segment, t: max(0.02, min(0.98, h.t)))
            d.edited.insert(h.element); d.shifts[h.element] = nil
        }
        model.selection = [h.element]
        if let made { model.nodes = [NodeRef(element: h.element, path: h.path, node: made)] }
        return true
    }

    private func stamp(_ p: CGPoint) -> DetailStroke { DetailStroke(center: image(p), radius: model.brushRadius, strength: model.tool == .protect ? -1 : 1) }

    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        mouse = p
        switch drag {
        case .none: break
        case .pan(let last):
            origin.x += p.x - last.x; origin.y += p.y - last.y; drag = .pan(last: p)
        case .split: splitAt = max(0.02, min(0.98, p.x / max(1, bounds.width)))
        case .marquee(let a, _, let add): drag = .marquee(from: a, to: p, additive: add)
        case .nodes(let refs, let last, let before, _):
            let at = image(p), d = at - last
            for (id, group) in Dictionary(grouping: refs, by: { $0.element }) { model.live(id) { el in for r in group { el.paths[r.path].moveNode(r.node, by: d) } } }
            drag = .nodes(refs: refs, last: at, before: before, moved: true)
        case .handle(let r, let out, let before, _):
            let at = image(p), free = e.modifierFlags.contains(.option)
            model.live(r.element) { $0.paths[r.path].moveHandle(r.node, outgoing: out, to: at, breakTangent: free) }
            drag = .handle(ref: r, outgoing: out, before: before, moved: true)
        case .brush(var s):
            if let l = s.last, l.center.distance(to: image(p)) > model.brushRadius * 0.35 { s.append(stamp(p)); drag = .brush(s) }
        case .area(let a, _): drag = .area(from: a, to: image(p))
        }
        needsDisplay = true
    }

    override func mouseUp(with e: NSEvent) {
        defer { drag = .none; needsDisplay = true; window?.invalidateCursorRects(for: self) }
        switch drag {
        case .marquee(let a, let b, let additive):
            guard let d = model.doc else { return }
            let p = image(a), q = pane(a).x == a.x ? Vec2((b.x - origin.x) / scale, (b.y - origin.y) / scale) : Vec2((b.x - paneWidth - origin.x) / scale, (b.y - origin.y) / scale)
            let r = Box(minX: min(p.x, q.x), minY: min(p.y, q.y), maxX: max(p.x, q.x), maxY: max(p.y, q.y))
            let tiny = hypot(a.x - b.x, a.y - b.y) < 4
            if model.tool == .node {
                if tiny { if !additive, element(at: a) == nil { model.nodes = []; model.selection = [] }; return }
                var found: Set<NodeRef> = []
                for el in d.art.elements where overlaps(el.bounds, r) { for (k, path) in el.paths.enumerated() { for (n, node) in path.nodes.enumerated() where r.contains(node.point) { found.insert(NodeRef(element: el.id, path: k, node: n)) } } }
                model.nodes = additive ? model.nodes.union(found) : found
                model.selection = Set(model.nodes.map { $0.element })
            } else {
                if tiny { if !additive { model.selection = []; model.nodes = [] }; return }
                let found = Set(d.art.elements.filter { overlaps($0.bounds, r) }.map { $0.id })
                model.selection = additive ? model.selection.union(found) : found
                model.nodes = []
            }
        case .nodes(let refs, _, let before, let moved):
            if moved { model.registerUndo(refs.count > 1 ? "Move Anchors" : "Move Anchor", before); for id in Set(refs.map { $0.element }) { model.finishLive(id) } }
        case .handle(let r, _, let before, let moved):
            if moved { model.registerUndo("Adjust Handle", before); model.finishLive(r.element) }
        case .brush(let s):
            if let d = model.doc { model.addStrokes(s, before: d) }
        case .area(let a, let b):
            guard let s = model.source else { return }
            let r = Box(minX: max(0, min(a.x, b.x)).rounded(), minY: max(0, min(a.y, b.y)).rounded(), maxX: min(Double(s.width), max(a.x, b.x)).rounded(), maxY: min(Double(s.height), max(a.y, b.y)).rounded())
            guard r.width > 12, r.height > 12 else { return }
            model.beginChange("Work Area")
            model.setScan { $0.region = r }
        default: break
        }
    }

    override func scrollWheel(with e: NSEvent) {
        guard model.source != nil else { return }
        let p = pane(convert(e.locationInWindow, from: nil))
        if e.modifierFlags.contains(.command) || e.modifierFlags.contains(.option) {
            zoom(to: scale * exp(Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.01 : 0.12)), around: p)
        } else {
            let k: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 12
            origin.x += e.scrollingDeltaX * k; origin.y += e.scrollingDeltaY * k
            needsDisplay = true
        }
    }
    override func magnify(with e: NSEvent) { zoom(to: scale * (1 + Double(e.magnification)), around: pane(convert(e.locationInWindow, from: nil))) }
    override func otherMouseDown(with e: NSEvent) { drag = .pan(last: convert(e.locationInWindow, from: nil)) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { drag = .none }

    // MARK: Keyboard

    override func keyDown(with e: NSEvent) {
        guard e.modifierFlags.intersection([.command, .control]).isEmpty, let ch = e.charactersIgnoringModifiers?.lowercased() else { super.keyDown(with: e); return }
        let big = e.modifierFlags.contains(.shift)
        switch e.keyCode {
        case 49: if !spaceDown { spaceDown = true; NSCursor.openHand.set() }; return
        case 51, 117: model.deleteSelection(); return
        case 53: model.nodes = []; model.selection = []; return
        case 123, 124, 125, 126:
            guard !model.nodes.isEmpty else { return }
            let d = (big ? 10 : 1) / max(1, scale)
            model.nudge([123: Vec2(-d, 0), 124: Vec2(d, 0), 125: Vec2(0, d), 126: Vec2(0, -d)][e.keyCode]!)
            return
        default: break
        }
        switch ch {
        case "v": model.tool = .select
        case "a": model.tool = .node
        case "=", "+": model.tool = .addNode
        case "-": model.tool = .removeNode
        case "h": model.tool = .hand
        case "z": model.tool = .zoom
        case "p": model.tool = .protect
        case "r": model.tool = .refine
        case "c": model.tool = .workArea
        case "l": model.view.loupe.toggle()
        case "]": model.step(1)
        case "[": model.step(-1)
        case ",", "<": model.brushRadius = max(3, model.brushRadius * 0.85)
        case ".", ">": model.brushRadius = min(2000, model.brushRadius * 1.18)
        default: super.keyDown(with: e)
        }
    }
    override func keyUp(with e: NSEvent) { if e.keyCode == 49 { spaceDown = false; NSCursor.arrow.set(); window?.invalidateCursorRects(for: self) } else { super.keyUp(with: e) } }

    // MARK: Dropping files

    private func dropped(_ s: NSDraggingInfo) -> URL? {
        (s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { dropped(s) == nil ? [] : .copy }
    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        guard let u = dropped(s) else { return false }
        (window?.windowController as? MainWindowController)?.openReplacing(u)
        return true
    }
}

struct CanvasHost: NSViewRepresentable {
    let model: Workspace
    func makeNSView(context: Context) -> CanvasView { CanvasView(model: model) }
    func updateNSView(_ v: CanvasView, context: Context) {}
}
