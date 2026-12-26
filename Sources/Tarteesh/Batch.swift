import AppKit
import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import TarteeshCore

enum Screen { case home, single, batch, inspect }

/// Which workspace a window shows. The single artwork and the batch keep their own state.
@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var screen = Screen.home
    let single = Workspace()
    let inspector = Workspace()
    let batch = BatchModel()
    weak var window: NSWindow?

    func show(_ s: Screen) {
        if screen == .inspect && s != .inspect { leaveInspection { self.screen = s; self.retitle() } } else { screen = s; retitle() }
    }

    func inspect(_ item: BatchItem) {
        guard item.state != .processing else { batch.note = "This file is being processed. It can be opened in a moment."; return }
        guard item.state != .failed || item.size.width > 0 else { batch.note = "This file cannot be opened."; return }
        let open = {
            self.batch.unqueue(item)
            self.screen = .inspect
            self.inspector.inspect(item, settings: item.own ?? self.batch.settings)
            self.retitle()
        }
        if screen == .inspect { leaveInspection(open) } else { open() }
    }

    /// Steps to the previous or next file that can be opened.
    func step(_ d: Int) {
        guard let item = inspector.batchItem else { return }
        let list = batch.shown.contains { $0 === item } ? batch.shown : batch.items
        guard let at = list.firstIndex(where: { $0 === item }) else { return }
        for k in 1..<max(2, list.count) {
            let next = list[((at + d * k) % list.count + list.count) % list.count]
            if next !== item, next.state != .processing, next.state != .failed { inspect(next); return }
        }
    }

    /// Drops the file's own settings and edits and refines it with the settings for all files.
    func reprocessInspected() {
        guard let item = inspector.batchItem, let doc = inspector.doc else { return }
        inspector.registerUndo("Reprocess", doc)
        var d = DocState(art: Artwork(width: doc.art.width, height: doc.art.height, dpi: doc.art.dpi))
        d.refine = batch.settings
        d.preset = Preset.matching(batch.settings)
        d.export = doc.export
        inspector.doc = d
        inspector.process()
        item.own = nil
    }

    /// Waits for any refinement under way, then keeps what was changed.
    private func leaveInspection(_ then: @escaping () -> Void) {
        guard let item = inspector.batchItem else { then(); return }
        if inspector.isBusy, inspector.error == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { MainActor.assumeIsolated { self.leaveInspection(then) } }
            return
        }
        if let doc = inspector.doc, !doc.art.elements.isEmpty, inspector.isDirty || item.doc == nil { batch.keep(doc, for: item) }
        inspector.isDirty = false
        inspector.endInspection()
        then()
    }

    private func retitle() {
        window?.isDocumentEdited = screen == .single && single.isDirty
        switch screen {
        case .home: window?.title = "Tarteesh"
        case .single: window?.title = single.title
        case .batch: window?.title = "Batch Processing"
        case .inspect: window?.title = inspector.batchItem?.name ?? "Tarteesh"
        }
    }
}

enum BatchState: String, CaseIterable, Identifiable {
    case waiting, processing, completed, failed
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

@MainActor
final class BatchItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    @Published var size: (width: Int, height: Int) = (0, 0)
    @Published var state = BatchState.waiting
    @Published var error = ""
    @Published var thumbnail: NSImage?
    /// Settings for this file alone, or nil to follow the batch.
    @Published var own: RefineSettings?
    /// The finished result: the refined paths and everything needed to go on editing them.
    var doc: DocState?
    /// Settings that produced `doc`.
    var used: RefineSettings?
    /// Edited by hand, so a change to the batch settings leaves it alone.
    var hand = false
    /// Written out as SVG since it was last changed.
    fileprivate(set) var saved = false
    fileprivate var token = CancelToken()

    init(_ url: URL) { self.url = url; name = url.lastPathComponent }
}

@MainActor
final class BatchModel: ObservableObject {
    enum Phase { case idle, running, paused }
    @Published private(set) var items: [BatchItem] = []
    @Published var settings = Preset.professional.settings
    @Published var selection: Set<UUID> = []
    /// Whether the settings panel acts on the selected files only.
    @Published var editsSelection = false
    @Published private(set) var phase = Phase.idle
    @Published var filter: BatchState?
    @Published var note = "" { didSet { if !note.isEmpty { fade() } } }
    @Published var report: Report?
    @Published var asksToClear = false
    @Published private(set) var exporting: Double?
    @Published private(set) var active = 0

    struct Report: Identifiable { let id = UUID(); var done: Int; var place: String; var failed: [String] = []; var renamed: [String] = []; var unfinished: [String] = [] }

    private var queue: [BatchItem] = []
    private var pace: [Double] = []
    private var lastPicked: UUID?
    private let work = DispatchQueue(label: "tarteesh.batch", qos: .userInitiated, attributes: .concurrent)
    private let previews = DispatchQueue(label: "tarteesh.previews", qos: .utility)

    // MARK: Files

    nonisolated static let types: [UTType] = [.png, .jpeg]
    nonisolated static func accepts(_ u: URL) -> Bool { ["png", "jpg", "jpeg"].contains(u.pathExtension.lowercased()) }

    func chooseFiles(in window: NSWindow?) {
        let p = NSOpenPanel()
        p.allowedContentTypes = BatchModel.types + [.folder]
        p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.canChooseFiles = true
        p.message = "Choose PNG files, or a folder of them."
        let done: (NSApplication.ModalResponse) -> Void = { r in if r == .OK { self.add(p.urls) } }
        if let window { p.beginSheetModal(for: window, completionHandler: done) } else { done(p.runModal()) }
    }

    /// Adds files, and everything suitable inside any folders.
    func add(_ urls: [URL]) {
        previews.async {
            var found: [URL] = [], skipped = 0
            for u in urls {
                var folder: ObjCBool = false
                guard FileManager.default.fileExists(atPath: u.path, isDirectory: &folder) else { continue }
                if folder.boolValue {
                    let list = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                    while let f = list?.nextObject() as? URL { if BatchModel.accepts(f) { found.append(f) } }
                } else if BatchModel.accepts(u) { found.append(u) } else { skipped += 1 }
            }
            found.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let list = found, left = skipped
            DispatchQueue.main.async { MainActor.assumeIsolated { self.insert(list, skipped: left) } }
        }
    }

    private func insert(_ urls: [URL], skipped: Int) {
        var known = Set(items.map { $0.url.standardizedFileURL.path }), repeats = 0
        for u in urls {
            guard known.insert(u.standardizedFileURL.path).inserted else { repeats += 1; continue }
            let i = BatchItem(u)
            items.append(i)
            if phase != .idle { queue.append(i) }
            preview(i)
        }
        var said: [String] = []
        if skipped > 0 { said.append("\(skipped) \(skipped == 1 ? "file was" : "files were") left out because only PNG and JPEG can be processed here.") }
        if repeats > 0 { said.append("\(repeats) already in the list.") }
        if !said.isEmpty { note = said.joined(separator: " ") }
        pump()
    }

    private func preview(_ i: BatchItem) {
        let url = i.url
        previews.async {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any],
                  let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
                DispatchQueue.main.async { MainActor.assumeIsolated { if i.state == .waiting { self.unqueue(i); i.error = "Damaged, or not a picture."; i.state = .failed; self.objectWillChange.send() } } }
                return
            }
            let o: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 380]
            let t = CGImageSourceCreateThumbnailAtIndex(s, 0, o as CFDictionary)
            let turned = ((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
            DispatchQueue.main.async { MainActor.assumeIsolated {
                i.size = turned ? (h, w) : (w, h)
                if i.state != .completed, let t { i.thumbnail = NSImage(cgImage: t, size: NSSize(width: t.width, height: t.height)) }
            } }
        }
    }

    func remove(_ ids: Set<UUID>) {
        for i in items where ids.contains(i.id) {
            // A running file gives its place in the queue back straight away.
            if i.state == .processing { active -= 1 }
            i.token.cancel()
        }
        queue.removeAll { ids.contains($0.id) }
        items.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        if selection.isEmpty { editsSelection = false }
        pump()
    }
    /// Empties the list for a new batch, asking first if finished work would be lost.
    func askToClear() { if hasUnexported || phase != .idle { asksToClear = true } else { clear() } }
    var clearWarning: String {
        let n = unexported
        return (n > 0 ? "\(n) finished \(n == 1 ? "file has" : "files have") not been exported yet and will be lost. " : "Files are still being processed. ")
            + "Your original pictures and the SVGs already exported are not touched."
    }
    /// The settings stay, and so do the files on disk.
    func clear() {
        for i in items { i.token.cancel() }
        items = []; queue = []; active = 0; phase = .idle
        selection = []; editsSelection = false; filter = nil; lastPicked = nil; pace = []; note = ""
    }
    func unqueue(_ i: BatchItem) { queue.removeAll { $0 === i } }

    // MARK: Counts

    var shown: [BatchItem] { filter.map { f in items.filter { $0.state == f } } ?? items }
    func count(_ s: BatchState) -> Int { items.reduce(0) { $0 + ($1.state == s ? 1 : 0) } }
    var completed: Int { count(.completed) }
    var fraction: Double { items.isEmpty ? 0 : Double(count(.completed) + count(.failed)) / Double(items.count) }
    var unexported: Int { items.reduce(0) { $0 + ($1.state == .completed && !$1.saved ? 1 : 0) } }
    var hasUnexported: Bool { unexported > 0 }
    func discard() { for i in items { i.saved = true } }
    /// Finished, but the settings have moved on since.
    func isChanged(_ i: BatchItem) -> Bool { i.state == .completed && !i.hand && i.used != (i.own ?? settings) }
    var fresh: [BatchItem] { items.filter { $0.state == .waiting || isChanged($0) } }
    var secondsLeft: Double? {
        guard phase == .running, pace.count > 1 else { return nil }
        let recent = pace.suffix(12)
        let left = (queue + items.filter { $0.state == .processing }).reduce(0.0) { $0 + Double($1.size.width * $1.size.height) }
        return left * recent.reduce(0, +) / Double(recent.count) / Double(max(1, active))
    }

    // MARK: Queue

    func processAll() { run(fresh + items.filter { $0.state == .failed }) }
    func retryFailed() { run(items.filter { $0.state == .failed }) }
    func run(_ list: [BatchItem]) {
        for i in list where i.state != .processing && !queue.contains(where: { $0 === i }) { i.state = .waiting; i.error = ""; queue.append(i) }
        guard !queue.isEmpty else { return }
        phase = .running
        pump()
    }
    func togglePause() { phase = phase == .paused ? .running : .paused; pump() }
    func cancel() {
        for i in items where i.state == .processing { i.token.cancel(); i.state = i.doc == nil ? .waiting : .completed }
        for i in queue where i.doc != nil { i.state = .completed }
        queue = []; active = 0; phase = .idle
    }

    /// Several files at once on a Mac with room for it. Each file already spreads over the cores, so a few are enough.
    private var lanes: Int {
        let biggest = max(1, queue.map { $0.size.width * $0.size.height }.max() ?? 1)
        return max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2, 160_000_000 / biggest))
    }

    private func pump() {
        guard phase == .running else { objectWillChange.send(); return }
        while active < lanes, !queue.isEmpty { start(queue.removeFirst()) }
        if active == 0 && queue.isEmpty { phase = .idle }
        objectWillChange.send()
    }

    private func start(_ i: BatchItem) {
        let token = CancelToken(), settings = i.own ?? self.settings, url = i.url, began = Date()
        i.token = token; i.state = .processing; i.error = ""
        active += 1
        work.async {
            // The same steps as a single artwork: ink field, sub-pixel edges, refinement, curve fitting.
            let r = Result { () throws -> (DocState, NSImage?) in
                try autoreleasepool {
                    let source = try Importer.load(Importer.open(url), page: 0)
                    let scan = ScanSettings()
                    let field = try InkFieldBuilder.build(from: source.pixels(), settings: scan, token: token)
                    let edges = try RefineEngine.analyse(field, settings: scan, token: token)
                    let result = try RefineEngine.refine(edges, settings: settings, token: token)
                    guard !result.elements.isEmpty else { throw TarteeshError.noInk }
                    var d = DocState(art: Artwork(width: Double(source.width), height: Double(source.height), dpi: source.dpi, elements: result.elements.map { $0.element }))
                    d.refine = settings
                    d.preset = Preset.matching(settings)
                    d.report = result.report
                    d.shifts = Dictionary(uniqueKeysWithValues: result.elements.map { ($0.element.id, $0.segmentShift) })
                    return (d, BatchModel.picture(d.art))
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                // A cancelled or removed file has already been dealt with.
                guard i.token === token, !token.isCancelled else { return }
                self.active -= 1
                switch r {
                case .success(let (d, t)):
                    i.doc = d; i.used = settings; i.hand = false; i.size = (Int(d.art.width), Int(d.art.height))
                    if let t { i.thumbnail = t }
                    i.state = .completed
                    i.saved = false
                    self.pace.append(Date().timeIntervalSince(began) / max(1, d.art.width * d.art.height))
                case .failure(let e):
                    i.doc = nil
                    if case TarteeshError.noInk = e { i.error = "No ink was found in this picture." } else { i.error = e.localizedDescription }
                    i.state = .failed
                }
                self.pump()
            } }
        }
    }

    /// Small drawing of a finished file for its card.
    nonisolated static func picture(_ art: Artwork) -> NSImage? {
        let k = min(1, 380 / max(art.width, art.height, 1))
        let w = max(1, Int(art.width * k)), h = max(1, Int(art.height * k))
        guard let c = Bitmap.context(w, h) else { return nil }
        c.setFillColor((art.background ?? .white).cgColor); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: CGFloat(k), y: -CGFloat(k))
        for e in art.elements { c.addPath(e.cgPath); c.setFillColor(e.fill.cgColor); c.fillPath(using: .evenOdd) }
        return c.makeImage().map { NSImage(cgImage: $0, size: NSSize(width: w, height: h)) }
    }

    /// Takes back a file after it was inspected.
    func keep(_ d: DocState, for i: BatchItem) {
        i.doc = d; i.state = .completed; i.error = ""
        i.size = (Int(d.art.width), Int(d.art.height))
        i.hand = !d.edited.isEmpty || !d.hidden.isEmpty || !d.strokes.isEmpty || !d.restored.isEmpty || !d.fills.isEmpty || d.defaultFill != .black || d.art.background != nil || d.scan != ScanSettings() || d.region != nil
        i.own = d.refine == settings ? nil : d.refine
        i.used = d.refine
        i.thumbnail = BatchModel.picture(d.art) ?? i.thumbnail
        i.saved = false
        pump()
    }

    // MARK: Settings

    var picked: [BatchItem] { items.filter { selection.contains($0.id) } }
    var scopeSettings: RefineSettings { editsSelection ? picked.first.map { $0.own ?? settings } ?? settings : settings }
    func change(_ f: (inout RefineSettings) -> Void) {
        if editsSelection, !picked.isEmpty { for i in picked { var s = i.own ?? settings; f(&s); i.own = s } } else { f(&settings) }
        objectWillChange.send()
    }
    func clearOwn() { for i in picked { i.own = nil }; editsSelection = false; objectWillChange.send() }

    func click(_ i: BatchItem, add: Bool, range: Bool) {
        guard items.contains(where: { $0 === i }) else { return }
        if range, let last = lastPicked, let a = shown.firstIndex(where: { $0.id == last }), let b = shown.firstIndex(where: { $0 === i }) {
            for k in min(a, b)...max(a, b) { selection.insert(shown[k].id) }
        } else if add {
            if selection.contains(i.id) { selection.remove(i.id) } else { selection.insert(i.id) }
        } else { selection = selection == [i.id] ? [] : [i.id] }
        lastPicked = i.id
        if selection.isEmpty { editsSelection = false }
    }

    private var fading: DispatchWorkItem?
    private func fade() {
        fading?.cancel()
        let w = DispatchWorkItem { MainActor.assumeIsolated { self.note = "" } }
        fading = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 7, execute: w)
    }

    // MARK: Export

    /// The selected finished files if several are selected, otherwise every finished file.
    private var forExport: [BatchItem] {
        let some = picked.filter { $0.state == .completed }
        return some.count > 1 ? some : items.filter { $0.state == .completed }
    }
    private struct Job: Sendable { let id: UUID; let source: String; let name: String; let art: Artwork; let options: SVGOptions }
    private func jobs() -> [Job] {
        let list = forExport, names = BatchFiles.outputNames(list.map { $0.name })
        return zip(list, names).compactMap { i, n in
            guard let d = i.doc else { return nil }
            var o = d.export.svg
            o.includeBackground = d.art.background != nil; o.cropToArtwork = d.export.cropToArtwork
            return Job(id: i.id, source: i.name, name: n, art: d.art, options: o)
        }
    }
    private func markSaved(_ ids: Set<UUID>) { for i in items where ids.contains(i.id) { i.saved = true } }
    private var unfinished: [String] { items.filter { $0.state != .completed }.map { $0.name + ($0.state == .failed ? ": " + $0.error : "") } }

    func exportToFolder(in window: NSWindow?) {
        let list = jobs()
        guard !list.isEmpty, let window else { return }
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = "Export Here"
        p.message = "Choose where to save \(list.count) SVG \(list.count == 1 ? "file" : "files"). Nothing already there is replaced."
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let folder = p.url else { return }
            let rest = self.unfinished
            self.exporting = 0
            self.work.async {
                var failed: [String] = [], renamed: [String] = [], written = Set<UUID>()
                for (k, j) in list.enumerated() {
                    let name = BatchFiles.freeName(j.name) { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
                    do {
                        let svg = SVGWriter.svg(j.art, options: j.options, title: (j.name as NSString).deletingPathExtension)
                        try Data(svg.utf8).write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
                        written.insert(j.id)
                        if name != j.name { renamed.append("\(j.name) saved as \(name)") }
                    } catch { failed.append("\(j.source): \(error.localizedDescription)") }
                    let f = Double(k + 1) / Double(list.count)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.exporting = f } }
                }
                let ids = written
                let report = Report(done: ids.count, place: "Saved in “\(folder.lastPathComponent)”. Your original pictures were not touched.", failed: failed, renamed: renamed, unfinished: rest)
                DispatchQueue.main.async { MainActor.assumeIsolated { self.exporting = nil; self.report = report; self.markSaved(ids) } }
            }
        }
    }

    func exportZip(in window: NSWindow?) {
        let list = jobs()
        guard !list.isEmpty, let window else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [.zip]
        p.nameFieldStringValue = "Tarteesh SVG files"
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let url = p.url else { return }
            let rest = self.unfinished
            self.exporting = 0
            self.work.async {
                var files: [(name: String, data: Data)] = []
                for (k, j) in list.enumerated() {
                    files.append((j.name, Data(SVGWriter.svg(j.art, options: j.options, title: (j.name as NSString).deletingPathExtension).utf8)))
                    let f = Double(k + 1) / Double(list.count)
                    DispatchQueue.main.async { MainActor.assumeIsolated { self.exporting = f } }
                }
                // Apple's zlib setting produces raw deflate data, which is what a ZIP holds.
                let packed = BatchFiles.zip(files) { try? ($0 as NSData).compressed(using: .zlib) as Data }
                let count = files.count
                let outcome = Result { try packed.write(to: url, options: .atomic) }
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    self.exporting = nil
                    switch outcome {
                    case .success: self.report = Report(done: count, place: "Saved as “\(url.lastPathComponent)”. Your original pictures were not touched.", unfinished: rest); self.markSaved(Set(list.map { $0.id }))
                    case .failure(let e): self.report = Report(done: 0, place: e.localizedDescription, unfinished: rest)
                    }
                } }
            }
        }
    }
}
