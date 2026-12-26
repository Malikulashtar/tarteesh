import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import TarteeshCore

enum CompareMode: String, Codable, CaseIterable, Identifiable {
    case original, refined, split, sideBySide, overlay
    var id: String { rawValue }
    var title: String {
        switch self {
        case .original: return "Original"
        case .refined: return "Refined"
        case .split: return "Split"
        case .sideBySide: return "Side by side"
        case .overlay: return "Overlay"
        }
    }
}

enum Tool: String, CaseIterable, Identifiable {
    case select, node, addNode, removeNode, hand, zoom, protect, refine, workArea
    var id: String { rawValue }
    var title: String {
        switch self {
        case .select: return "Select letters and marks"
        case .node: return "Edit anchors and handles"
        case .addNode: return "Add anchor"
        case .removeNode: return "Remove anchor"
        case .hand: return "Pan"
        case .zoom: return "Zoom"
        case .protect: return "Protect detail (brush)"
        case .refine: return "Refine further (brush)"
        case .workArea: return "Work area"
        }
    }
    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .node: return "point.topleft.down.to.point.bottomright.curvepath"
        case .addNode: return "plus.circle"
        case .removeNode: return "minus.circle"
        case .hand: return "hand.raised"
        case .zoom: return "magnifyingglass"
        case .protect: return "shield.lefthalf.filled"
        case .refine: return "paintbrush.pointed"
        case .workArea: return "crop"
        }
    }
    var key: String {
        switch self {
        case .select: return "V"
        case .node: return "A"
        case .addNode: return "="
        case .removeNode: return "-"
        case .hand: return "H"
        case .zoom: return "Z"
        case .protect: return "P"
        case .refine: return "R"
        case .workArea: return "C"
        }
    }
}

struct NodeRef: Hashable { var element: Int; var path: Int; var node: Int }

struct ViewOptions: Codable, Hashable {
    var mode = CompareMode.split
    var anchors = true
    var handles = true
    var outlines = true
    var scanPoints = false
    var grid = false
    var shiftMap = false
    var removedSpecks = false
    var loupe = false
    var checkerboard = false
    var overlayOpacity = 0.55
    // Stored as "switched off", and optional, so projects saved before these existed still open.
    private var extremaOff: Bool?
    private var betweenOff: Bool?
    /// Marks the anchors that sit on an extremum.
    var extrema: Bool { get { extremaOff != true } set { extremaOff = newValue ? nil : true } }
    /// Marks the anchors that sit neither on an extremum nor on a corner.
    var between: Bool { get { betweenOff != true } set { betweenOff = newValue ? nil : true } }
}

/// Everything that undo, redo and project files keep.
struct DocState: Codable, Equatable {
    var art: Artwork
    var scan = ScanSettings()
    var refine = Preset.professional.settings
    var preset: Preset? = .professional
    var strokes: [DetailStroke] = []
    var region: Box?
    /// Specks the user asked to keep.
    var restored: Set<Int> = []
    /// Elements the user deleted.
    var hidden: Set<Int> = []
    /// Elements edited by hand. Changing the sliders leaves these alone.
    var edited: Set<Int> = []
    /// The only elements that get extremum nodes, or nil for all.
    var extremaOnly: Set<Int>?
    var defaultFill = RGBA.black
    var fills: [Int: RGBA] = [:]
    var report = FidelityReport()
    var shifts: [Int: [[Double]]] = [:]
    var export = ExportSettings()

    mutating func countAnchors() {
        var kinds: [NodeKind: Int] = [:], extrema = 0, tips = 0
        for e in art.elements { for p in e.paths { for i in p.nodes.indices {
            kinds[p.nodes[i].kind, default: 0] += 1
            if p.extremum(at: i) != nil { extrema += 1 } else if p.nodes[i].tip == true, p.nodes[i].kind.isSmooth { tips += 1 }
        } } }
        report.anchors = art.nodeCount
        report.symmetric = kinds[.symmetric] ?? 0; report.smooth = kinds[.smooth] ?? 0
        report.corners = kinds[.corner] ?? 0; report.cusps = kinds[.cusp] ?? 0
        report.extrema = extrema; report.tips = tips
    }
}

struct Busy: Equatable { var title: String; var fraction: Double }

@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var source: SourceArt?
    @Published var doc: DocState? { didSet { changed.send() } }
    @Published var view = ViewOptions() { didSet { changed.send() } }
    @Published var tool = Tool.select { didSet { changed.send() } }
    @Published var selection: Set<Int> = [] { didSet { changed.send() } }
    @Published var nodes: Set<NodeRef> = [] { didSet { changed.send() } }
    @Published var brushRadius = 40.0 { didSet { changed.send() } }
    @Published private(set) var busy: Busy?
    @Published var error: String?
    @Published var pending: PendingImport?
    @Published var zoom = 1.0
    @Published var fileURL: URL?
    @Published var showShortcuts = false
    /// Raised whenever the canvas needs drawing again.
    let changed = PassthroughSubject<Void, Never>()
    let undo = UndoManager()
    /// Set while this workspace shows one file of a batch.
    @Published private(set) var batchItem: BatchItem?
    weak var canvas: CanvasView?
    weak var window: NSWindow?

    private(set) var analysis: ScanAnalysis?
    private var field: InkField?
    private var fieldKey: ScanSettings?
    private var analysisKey: AnalysisKey?
    private struct AnalysisKey: Equatable { var scan: ScanSettings; var region: Box? }

    private let worker = DispatchQueue(label: "tarteesh.engine", qos: .userInitiated)
    private var token = CancelToken()
    private var running = false
    private var again = false
    private var generation = 0
    private var scanChangeAccepted = false
    private var pathCache: [Int: CGPath] = [:]

    var isDirty = false { didSet { window?.isDocumentEdited = isDirty } }
    var title: String { fileURL?.deletingPathExtension().lastPathComponent ?? source.map { ($0.recipe.fileName as NSString).deletingPathExtension } ?? "Tarteesh" }
    var isSVGSource: Bool { !(source?.importedPaths.isEmpty ?? true) }

    // MARK: Opening

    func open(_ url: URL) {
        if url.pathExtension.lowercased() == ProjectFile.ext { openProject(url); return }
        begin("Opening \(url.lastPathComponent)")
        worker.async {
            let r = Result { try Importer.open(url) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.busy = nil
                switch r {
                case .success(let p): if p.pageCount > 1 { self.pending = p } else { self.load(p, page: 0) }
                case .failure(let e): self.error = e.localizedDescription
                }
            } }
        }
    }

    func load(_ p: PendingImport, page: Int) {
        pending = nil
        begin("Reading \(p.url.lastPathComponent)")
        worker.async {
            let r = Result { try Importer.load(p, page: page) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.busy = nil
                switch r {
                case .success(let s):
                    self.adopt(s, doc: DocState(art: Artwork(width: Double(s.width), height: Double(s.height), dpi: s.dpi)))
                    self.fileURL = nil
                    self.isDirty = false
                    NSDocumentController.shared.noteNewRecentDocumentURL(p.url)
                    self.canvas?.fit()
                    self.process()
                case .failure(let e): self.error = e.localizedDescription
                }
            } }
        }
    }

    private func adopt(_ s: SourceArt, doc d: DocState) {
        token.cancel(); generation += 1
        running = false; again = false
        analysis = nil; field = nil; fieldKey = nil; analysisKey = nil
        pathCache = [:]; selection = []; nodes = []; scanChangeAccepted = false
        undo.removeAllActions()
        source = s
        doc = d
        window?.title = title
    }

    /// Opens one file of a batch with the result it already has, or refines it now if it has none.
    func inspect(_ item: BatchItem, settings: RefineSettings) {
        batchItem = item
        clear()
        begin("Opening \(item.name)")
        let url = item.url
        worker.async {
            let r = Result { try Importer.load(Importer.open(url), page: 0) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.batchItem === item else { return }
                self.busy = nil
                switch r {
                case .success(let s):
                    var d = item.doc ?? DocState(art: Artwork(width: Double(s.width), height: Double(s.height), dpi: s.dpi))
                    if item.doc == nil { d.refine = settings; d.preset = Preset.matching(settings) }
                    self.adopt(s, doc: d)
                    self.isDirty = false
                    self.view.mode = .split
                    self.canvas?.fit()
                    self.process(replaceArt: item.doc == nil)
                case .failure(let e): self.error = e.localizedDescription
                }
            } }
        }
    }
    func endInspection() { batchItem = nil; cancelProcessing(); clear() }
    /// Lets go of the current artwork, so one file's result can never be taken for another's.
    private func clear() {
        generation += 1; running = false; again = false; busy = nil; error = nil
        analysis = nil; field = nil; fieldKey = nil; analysisKey = nil
        undo.removeAllActions(); selection = []; nodes = []; pathCache = [:]
        source = nil; doc = nil
    }
    var isBusy: Bool { running || again || busy != nil }

    private func openProject(_ url: URL) {
        begin("Opening \(url.lastPathComponent)")
        worker.async {
            let r = Result { try ProjectFile.read(url) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self.busy = nil
                switch r {
                case .success(let (s, d, v)):
                    self.adopt(s, doc: d)
                    self.view = v
                    self.fileURL = url
                    self.isDirty = false
                    self.window?.title = self.title
                    NSDocumentController.shared.noteNewRecentDocumentURL(url)
                    self.canvas?.fit()
                    self.process(replaceArt: false)
                case .failure(let e): self.error = e.localizedDescription
                }
            } }
        }
    }

    @discardableResult
    func save(as url: URL) -> Bool {
        guard let source, let doc else { return false }
        do {
            try ProjectFile.write(url, source: source, doc: doc, view: view)
            fileURL = url; isDirty = false; window?.title = title
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            return true
        } catch { self.error = "The project could not be saved. \(error.localizedDescription)"; return false }
    }

    // MARK: Processing

    private func begin(_ title: String) { busy = Busy(title: title, fraction: 0) }

    func cancelProcessing() {
        token.cancel(); again = false
    }

    /// Runs whatever stages are out of date. If a run is under way the newest settings are picked up when it ends.
    func process(replaceArt: Bool = true) {
        guard let source, let doc else { return }
        if running { again = true; return }
        running = true
        let run = CancelToken()
        token = run
        generation += 1
        let mine = generation
        let scan = doc.scan, region = doc.region, refine = doc.refine, strokes = doc.strokes, restored = doc.restored, only = doc.extremaOnly
        let key = AnalysisKey(scan: scan, region: region)
        let goodField = fieldKey.map { $0.polarity == scan.polarity && $0.evenLighting == scan.evenLighting && $0.denoise == scan.denoise } ?? false ? field : nil
        let goodAnalysis = analysisKey == key ? analysis : nil
        begin(goodAnalysis == nil ? "Reading the ink edges" : "Refining curves")
        let report: @Sendable (String, Double) -> Void = { title, f in
            DispatchQueue.main.async { MainActor.assumeIsolated { if self.generation == mine, self.running { self.busy = Busy(title: title, fraction: f) } } }
        }
        worker.async {
            let r = Result { () throws -> (InkField, ScanAnalysis, RefineResult?) in
                let f: InkField
                if let goodField { f = goodField } else {
                    let px = try source.pixels()
                    report("Separating ink from paper", 0.08)
                    f = try InkFieldBuilder.build(from: px, settings: scan, token: run)
                }
                let a: ScanAnalysis
                if let goodAnalysis { a = goodAnalysis } else {
                    report("Reading the ink edges", 0.25)
                    a = try RefineEngine.analyse(f, settings: scan, region: region, token: run) { report("Measuring edges and corners", 0.25 + 0.4 * $0) }
                }
                if !replaceArt { return (f, a, nil) }
                let base = goodAnalysis == nil ? 0.65 : 0
                let out = try RefineEngine.refine(a, settings: refine, strokes: strokes, restored: restored, extremaOnly: only, token: run) { report("Refining curves", base + (1 - base) * $0) }
                return (f, a, out)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard self.generation == mine else { return }
                self.running = false
                self.busy = nil
                switch r {
                case .success(let (f, a, out)):
                    self.field = f; self.fieldKey = scan; self.analysis = a; self.analysisKey = key
                    if let out { self.merge(out, newTrace: goodAnalysis == nil) }
                    self.changed.send()
                case .failure(let e):
                    if case TarteeshError.cancelled = e { break }
                    self.error = e.localizedDescription
                }
                if self.again { self.again = false; self.process() }
            } }
        }
    }

    private func merge(_ r: RefineResult, newTrace: Bool) {
        guard var d = doc else { return }
        var kept: [Int: Element] = [:]
        if !newTrace { for e in d.art.elements where d.edited.contains(e.id) { kept[e.id] = e } }
        if newTrace && !d.fills.isEmpty {
            // Numbering changes with a new trace, so carry colours over by position.
            var moved: [Int: RGBA] = [:]
            for old in d.art.elements { if let c = d.fills[old.id], let n = r.elements.first(where: { $0.element.bounds.center.distance(to: old.bounds.center) < 3 }) { moved[n.element.id] = c } }
            d.fills = moved
        }
        var elements: [Element] = []
        var shifts: [Int: [[Double]]] = [:]
        for item in r.elements where !d.hidden.contains(item.element.id) {
            if var k = kept[item.element.id] {
                // Hand-edited pieces are not refined again, so their extrema are divided in directly.
                if d.refine.addExtrema, d.extremaOnly?.contains(k.id) ?? true { for i in k.paths.indices { k.paths[i].insertExtrema(prominence: max(0.4, 0.013 * d.report.penWidth)) } }
                elements.append(k); continue
            }
            var e = item.element
            e.fill = d.fills[e.id] ?? d.defaultFill
            elements.append(e); shifts[e.id] = item.segmentShift
        }
        d.art.elements = elements
        d.shifts = shifts
        d.report = r.report
        d.countAnchors()
        d.report.elements = elements.count
        if isSVGSource { d.report.rawPoints = source?.importedPaths.reduce(0) { $0 + $1.nodes.count } ?? d.report.rawPoints }
        pathCache = [:]
        let ids = Set(elements.map { $0.id })
        selection = selection.intersection(ids)
        nodes = nodes.filter { n in d.art.index(of: n.element).map { d.art.elements[$0].paths.indices.contains(n.path) && d.art.elements[$0].paths[n.path].nodes.indices.contains(n.node) } ?? false }
        doc = d
    }

    // MARK: Changing settings

    /// Call before a slider starts moving, so the whole drag undoes as one step.
    func beginChange(_ name: String) { if let doc { registerUndo(name, doc) } }

    func setRefine(_ change: (inout RefineSettings) -> Void) {
        guard var d = doc else { return }
        change(&d.refine)
        guard d.refine != doc?.refine else { return }
        d.preset = Preset.matching(d.refine)
        doc = d
        process()
    }

    func apply(_ p: Preset) {
        guard var d = doc else { return }
        registerUndo("\(p.title) Preset", d)
        d.refine = p.applied(to: d.refine); d.preset = p
        doc = d
        process()
    }

    /// Extremum nodes on every contour, or only on the selected pieces.
    func setExtremaScope(selected: Bool) {
        guard var d = doc else { return }
        if selected && selection.isEmpty { return }
        let only = selected ? selection : nil
        guard only != d.extremaOnly else { return }
        registerUndo("Extremum Nodes", d)
        d.extremaOnly = only
        doc = d
        process()
    }

    /// Changes that re-read the scan. They renumber every element, so hand edits cannot be carried over.
    func setScan(_ change: @escaping (inout DocState) -> Void) {
        guard var d = doc else { return }
        if !d.edited.isEmpty && !scanChangeAccepted {
            DispatchQueue.main.async {
                let a = NSAlert()
                a.messageText = "Replace your hand edits?"
                a.informativeText = "Reading the scan again redraws every path, including \(d.edited.count) you edited by hand. You can undo this."
                a.addButton(withTitle: "Read Again"); a.addButton(withTitle: "Keep My Edits")
                if a.runModal() == .alertFirstButtonReturn { self.scanChangeAccepted = true; self.setScan(change) } else { self.objectWillChange.send() }
            }
            return
        }
        change(&d)
        guard d != doc else { return }
        d.edited = []; d.hidden = []; d.restored = []; d.extremaOnly = nil
        doc = d
        selection = []; nodes = []
        process()
    }

    // MARK: Undo

    func registerUndo(_ name: String, _ before: DocState) {
        undo.registerUndo(withTarget: self) { t in MainActor.assumeIsolated { t.swap(to: before, name) } }
        undo.setActionName(name)
        isDirty = true
    }

    private func swap(to state: DocState, _ name: String) {
        guard let now = doc else { return }
        // Drop any run still under way, so its result cannot land on top of the restored state.
        token.cancel(); again = false; generation += 1; running = false; busy = nil
        let rescan = now.scan != state.scan || now.region != state.region
        pathCache = [:]
        nodes = []
        doc = state
        selection = selection.intersection(Set(state.art.elements.map { $0.id }))
        registerUndo(name, now)
        if rescan {
            // Bring the analysis back in step without touching the restored artwork.
            process(replaceArt: false)
        }
    }

    /// Applies an edit to the document as one undo step.
    func edit(_ name: String, _ body: (inout DocState) -> Void) {
        guard var d = doc else { return }
        let before = d
        body(&d)
        guard d != before else { return }
        registerUndo(name, before)
        d.countAnchors()
        pathCache = [:]
        doc = d
    }

    /// Changes one element while dragging, without adding undo steps.
    func live(_ id: Int, _ body: (inout Element) -> Void) {
        guard var d = doc, let i = d.art.index(of: id) else { return }
        doc = nil // keep the arrays uniquely owned, so large artwork is not copied on every move
        body(&d.art.elements[i])
        d.edited.insert(id)
        d.shifts[id] = nil
        pathCache[id] = nil
        doc = d
    }

    func finishLive(_ id: Int) {
        guard var d = doc, let i = d.art.index(of: id) else { return }
        d.art.elements[i].updateBounds()
        d.countAnchors()
        doc = d
    }

    func path(_ e: Element) -> CGPath {
        if let p = pathCache[e.id] { return p }
        let p = e.cgPath
        pathCache[e.id] = p
        return p
    }

    // MARK: Editing commands

    private func editNodes(_ name: String, _ body: (inout BezierPath, Set<Int>) -> Void) {
        let groups = Dictionary(grouping: nodes) { [$0.element, $0.path] }
        guard !groups.isEmpty else { return }
        edit(name) { d in
            for (k, refs) in groups {
                guard let i = d.art.index(of: k[0]) else { continue }
                body(&d.art.elements[i].paths[k[1]], Set(refs.map { $0.node }))
                d.art.elements[i].updateBounds()
                d.edited.insert(k[0]); d.shifts[k[0]] = nil
            }
        }
    }

    func convertSelected(to kind: NodeKind) {
        editNodes(kind.isSmooth ? "Make Smooth" : "Make Corner") { p, set in for i in set { p.convertNode(i, to: kind) } }
    }
    func smoothSelected() { editNodes("Smooth Anchors") { p, set in for _ in 0..<2 { p.smoothNodes(set) } } }

    func nudge(_ v: Vec2) { editNodes("Move Anchors") { p, set in for i in set { p.moveNode(i, by: v) } } }

    func deleteSelection() {
        if !nodes.isEmpty {
            editNodes("Remove Anchors") { p, set in for i in set.sorted(by: >) { p.removeNode(i) } }
            nodes = []
        } else if !selection.isEmpty {
            let gone = selection
            edit(gone.count == 1 ? "Delete Element" : "Delete Elements") { d in
                d.art.elements.removeAll { gone.contains($0.id) }
                d.hidden.formUnion(gone)
                d.report.elements = d.art.elements.count
            }
            selection = []
        }
    }

    func setFill(_ c: RGBA) {
        guard doc != nil else { return }
        let ids = selection
        edit("Fill Colour") { d in
            if ids.isEmpty { d.defaultFill = c; d.fills = [:] } else { for i in ids { d.fills[i] = c } }
            for k in d.art.elements.indices where ids.isEmpty || ids.contains(d.art.elements[k].id) { d.art.elements[k].fill = c }
        }
    }
    var currentFill: RGBA {
        guard let d = doc else { return .black }
        if let s = selection.first, let i = d.art.index(of: s) { return d.art.elements[i].fill }
        return d.defaultFill
    }
    func useInkColour() { if let c = analysis?.inkColor { setFill(c) } }
    func setBackground(_ c: RGBA?) { edit("Background") { $0.art.background = c; $0.export.includeBackground = c != nil } }

    /// Drops hand edits on the selected elements and refines them from the scan again.
    func refineAgain() {
        guard let d = doc else { return }
        let ids = selection.isEmpty ? d.edited : selection.intersection(d.edited)
        guard !ids.isEmpty else { return }
        edit("Refine Again") { $0.edited.subtract(ids) }
        process()
    }

    func restoreSpeck(at p: Vec2, reach: Double) -> Bool {
        guard let a = analysis, let d = doc else { return false }
        let hit = a.specks.first { !d.restored.contains($0.id) && $0.bounds.insetBy(-reach).contains(p) }
        guard let hit else { return false }
        edit("Keep Speck") { $0.restored.insert(hit.id) }
        process()
        return true
    }

    func addStrokes(_ s: [DetailStroke], before: DocState) {
        guard doc != nil, !s.isEmpty else { return }
        var d = before
        registerUndo(s[0].strength < 0 ? "Protect Detail" : "Refine Further", before)
        d.strokes = before.strokes + s
        doc = d
        process()
    }
    func clearStrokes() { guard !(doc?.strokes.isEmpty ?? true) else { return }; edit("Clear Brushwork") { $0.strokes = [] }; process() }

    /// Elements in reading order: line by line, right to left.
    func step(_ direction: Int) {
        guard let d = doc, !d.art.elements.isEmpty else { return }
        let row = max(20, d.report.penWidth * 9)
        let order = d.art.elements.sorted {
            let a = Int($0.bounds.center.y / row), b = Int($1.bounds.center.y / row)
            return a == b ? $0.bounds.center.x > $1.bounds.center.x : a < b
        }
        let at = selection.first.flatMap { s in order.firstIndex { $0.id == s } }
        let next = at.map { ($0 + direction + order.count) % order.count } ?? 0
        selection = [order[next].id]; nodes = []
        canvas?.reveal(order[next].bounds)
    }

    func selectAll() {
        guard let d = doc else { return }
        if tool == .node, !selection.isEmpty {
            var all: Set<NodeRef> = []
            for e in d.art.elements where selection.contains(e.id) { for (p, q) in e.paths.enumerated() { for n in q.nodes.indices { all.insert(NodeRef(element: e.id, path: p, node: n)) } } }
            nodes = all
        } else { selection = Set(d.art.elements.map { $0.id }) }
    }
}
