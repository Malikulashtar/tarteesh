import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TarteeshCore

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let app = AppModel()
    /// The workspace the menus act on: the single artwork, or the batch file being inspected.
    var model: Workspace { app.screen == .inspect ? app.inspector : app.single }

    init() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: min(1520, screen.width * 0.94), height: min(960, screen.height * 0.94))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: w)
        w.title = "Tarteesh"
        w.appearance = NSAppearance(named: .darkAqua)
        w.titlebarAppearsTransparent = true
        w.backgroundColor = Theme.panel
        w.minSize = NSSize(width: 1120, height: 640)
        w.collectionBehavior = [.fullScreenPrimary]
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.tabbingMode = .disallowed
        let host = NSHostingView(rootView: RootView(app: app))
        host.sizingOptions = []
        w.contentView = host
        w.center()
        app.window = w; app.single.window = w; app.inspector.window = w
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { model.undo }

    // MARK: Files

    @objc func openArtwork(_ sender: Any?) {
        if app.screen == .batch { app.batch.chooseFiles(in: window); return }
        let p = NSOpenPanel()
        p.allowedContentTypes = Importer.types + [UTType("com.tarteesh.project") ?? UTType(filenameExtension: ProjectFile.ext) ?? .package]
        p.allowsMultipleSelection = false
        p.message = "Choose a scan, a PDF, an SVG trace, or a Tarteesh project."
        guard let window else { return }
        p.beginSheetModal(for: window) { r in if r == .OK, let u = p.url { self.openReplacing(u) } }
    }

    /// Opens here when the window is empty or its work is saved, otherwise in a new window.
    func openReplacing(_ url: URL) {
        if app.screen != .inspect { app.show(.single) }
        if app.screen == .inspect || (model.source != nil && model.isDirty) { if let w = AppDelegate.shared?.newWindow() { w.app.show(.single); w.model.open(url) } } else { model.open(url) }
    }

    @objc func saveDocument(_ sender: Any?) { if let u = model.fileURL { model.save(as: u) } else { saveDocumentAs(sender) } }
    @objc func saveDocumentAs(_ sender: Any?) { savePanel { _ in } }

    private func savePanel(_ done: @escaping (Bool) -> Void) {
        let model = self.model
        guard let window, model.doc != nil else { done(false); return }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType("com.tarteesh.project") ?? UTType(filenameExtension: ProjectFile.ext) ?? .package]
        p.nameFieldStringValue = model.title
        p.beginSheetModal(for: window) { r in done(r == .OK && p.url.map { model.save(as: $0) } ?? false) }
    }

    @objc func exportArtwork(_ sender: Any?) {
        if app.screen == .batch { app.batch.exportToFolder(in: window); return }
        guard let window, let d = model.doc, !d.art.elements.isEmpty else { return }
        let p = NSSavePanel()
        p.allowedContentTypes = [d.export.format.type]
        p.nameFieldStringValue = model.title
        p.message = "The original scan is never changed."
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let u = p.url else { return }
            do { try Exporter.write(d.art, to: u, settings: d.export) } catch { self.model.error = "The file could not be exported. \(error.localizedDescription)" }
        }
    }

    func windowShouldClose(_ w: NSWindow) -> Bool {
        if app.batch.hasUnexported {
            let a = NSAlert()
            a.messageText = "Close without exporting the batch?"
            a.informativeText = "The refined files have not been exported yet. Your original pictures are not affected."
            a.addButton(withTitle: "Go Back"); a.addButton(withTitle: "Close")
            a.beginSheetModal(for: w) { r in if r == .alertSecondButtonReturn { self.app.batch.discard(); DispatchQueue.main.async { w.performClose(nil) } } }
            return false
        }
        let model = app.single
        guard model.isDirty, model.doc != nil else { return true }
        let a = NSAlert()
        a.messageText = "Save changes to “\(model.title)”?"
        a.informativeText = "Your edits will be lost if you don’t save them."
        a.addButton(withTitle: "Save"); a.addButton(withTitle: "Cancel"); a.addButton(withTitle: "Don’t Save")
        a.beginSheetModal(for: w) { r in
            switch r {
            case .alertFirstButtonReturn:
                if let u = model.fileURL { if model.save(as: u) { w.close() } } else { DispatchQueue.main.async { self.savePanel { if $0 { w.close() } } } }
            case .alertThirdButtonReturn: model.isDirty = false; w.close()
            default: break
            }
        }
        return false
    }
    func windowWillClose(_ n: Notification) { app.batch.cancel(); app.single.cancelProcessing(); app.inspector.cancelProcessing(); AppDelegate.shared?.closed(self) }

    // MARK: Commands

    @objc func undoEdit(_ s: Any?) { model.undo.undo() }
    @objc func redoEdit(_ s: Any?) { model.undo.redo() }
    @objc func deleteItems(_ s: Any?) { model.deleteSelection() }
    @objc func selectEverything(_ s: Any?) { model.selectAll() }
    @objc func deselectEverything(_ s: Any?) { model.selection = []; model.nodes = [] }
    @objc func makeSmooth(_ s: Any?) { model.convertSelected(to: .smooth) }
    @objc func makeSymmetric(_ s: Any?) { model.convertSelected(to: .symmetric) }
    @objc func makeCorner(_ s: Any?) { model.convertSelected(to: .corner) }
    @objc func evenOut(_ s: Any?) { model.smoothSelected() }
    @objc func refineAgain(_ s: Any?) { model.refineAgain() }
    @objc func setMode(_ s: NSMenuItem) { model.view.mode = CompareMode.allCases[s.tag] }
    @objc func zoomIn(_ s: Any?) { model.canvas?.zoom(by: 1.25) }
    @objc func zoomOut(_ s: Any?) { model.canvas?.zoom(by: 0.8) }
    @objc func zoomFit(_ s: Any?) { model.canvas?.fit() }
    @objc func zoomActual(_ s: Any?) { model.canvas?.zoom(to: 1) }
    @objc func toggleAnchors(_ s: Any?) { model.view.anchors.toggle() }
    @objc func toggleHandles(_ s: Any?) { model.view.handles.toggle() }
    @objc func toggleOutlines(_ s: Any?) { model.view.outlines.toggle() }
    @objc func toggleGrid(_ s: Any?) { model.view.grid.toggle() }
    @objc func toggleShift(_ s: Any?) { model.view.shiftMap.toggle() }
    @objc func toggleLoupe(_ s: Any?) { model.view.loupe.toggle() }
    @objc func showHome(_ s: Any?) { app.show(.home) }
    @objc func showSingle(_ s: Any?) { app.show(.single) }
    @objc func showBatch(_ s: Any?) { app.show(.batch) }
    @objc func showShortcuts(_ s: Any?) { model.showShortcuts = true }

    func validateMenuItem(_ m: NSMenuItem) -> Bool {
        let editing = app.screen == .single || app.screen == .inspect
        let has = editing && model.doc != nil, nodes = editing && !model.nodes.isEmpty
        switch m.action {
        case #selector(undoEdit): m.title = model.undo.undoMenuItemTitle; return editing && model.undo.canUndo
        case #selector(redoEdit): m.title = model.undo.redoMenuItemTitle; return editing && model.undo.canRedo
        case #selector(makeSmooth), #selector(makeSymmetric), #selector(makeCorner), #selector(evenOut): return nodes
        case #selector(deleteItems): return nodes || !model.selection.isEmpty
        case #selector(refineAgain): return !(model.doc?.edited.isEmpty ?? true)
        case #selector(setMode): m.state = CompareMode.allCases[m.tag] == model.view.mode ? .on : .off; return has
        case #selector(toggleAnchors): m.state = model.view.anchors ? .on : .off; return has
        case #selector(toggleHandles): m.state = model.view.handles ? .on : .off; return has
        case #selector(toggleOutlines): m.state = model.view.outlines ? .on : .off; return has
        case #selector(toggleGrid): m.state = model.view.grid ? .on : .off; return has
        case #selector(toggleShift): m.state = model.view.shiftMap ? .on : .off; return has
        case #selector(toggleLoupe): m.state = model.view.loupe ? .on : .off; return has
        case #selector(saveDocument), #selector(saveDocumentAs), #selector(selectEverything), #selector(deselectEverything),
             #selector(zoomIn), #selector(zoomOut), #selector(zoomFit), #selector(zoomActual): return has
        case #selector(exportArtwork): return app.screen == .batch ? app.batch.completed > 0 : has && !(model.doc?.art.elements.isEmpty ?? true)
        case #selector(showHome), #selector(showSingle), #selector(showBatch): return true
        default: return true
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static weak var shared: AppDelegate?
    private var windows: [MainWindowController] = []
    private let recent = NSMenu(title: "Open Recent")

    override init() { super.init(); AppDelegate.shared = self }

    @discardableResult
    func newWindow() -> MainWindowController {
        let c = MainWindowController()
        if let last = windows.last?.window { c.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 26, y: last.frame.maxY - 26)) }
        windows.append(c)
        c.showWindow(nil)
        return c
    }
    func closed(_ c: MainWindowController) { DispatchQueue.main.async { self.windows.removeAll { $0 === c } } }

    func applicationWillFinishLaunching(_ n: Notification) { NSApp.mainMenu = buildMenu() }
    func applicationDidFinishLaunching(_ n: Notification) {
        if windows.isEmpty { newWindow() }
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ a: NSApplication) -> Bool { true }
    func application(_ a: NSApplication, open urls: [URL]) {
        if urls.count > 1, urls.allSatisfy({ BatchModel.accepts($0) }) {
            let w = windows.first { $0.model.source == nil } ?? newWindow()
            w.app.show(.batch); w.app.batch.add(urls)
            return
        }
        for u in urls {
            let w = windows.first { $0.model.source == nil && $0.model.busy == nil } ?? newWindow()
            w.app.show(.single); w.app.single.open(u)
        }
    }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply {
        let dirty = windows.filter { ($0.app.single.isDirty && $0.app.single.doc != nil) || $0.app.batch.hasUnexported }
        guard !dirty.isEmpty else { return .terminateNow }
        let q = NSAlert()
        q.messageText = dirty.count == 1 ? "Quit without saving “\(dirty[0].app.batch.hasUnexported ? "your batch" : dirty[0].app.single.title)”?" : "Quit without saving \(dirty.count) projects?"
        q.informativeText = "Your edits will be lost if you don’t save them."
        q.addButton(withTitle: "Go Back"); q.addButton(withTitle: "Quit Without Saving")
        return q.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    @objc func newDocument(_ s: Any?) { newWindow() }
    @objc func openDocument(_ s: Any?) { ((NSApp.keyWindow?.windowController as? MainWindowController) ?? newWindow()).openArtwork(s) }
    @objc func openRecent(_ s: NSMenuItem) {
        guard let u = s.representedObject as? URL else { return }
        ((NSApp.keyWindow?.windowController as? MainWindowController) ?? newWindow()).openReplacing(u)
    }
    func menuNeedsUpdate(_ m: NSMenu) {
        guard m === recent else { return }
        m.removeAllItems()
        for u in NSDocumentController.shared.recentDocumentURLs {
            let i = NSMenuItem(title: u.lastPathComponent, action: #selector(openRecent), keyEquivalent: "")
            i.representedObject = u; i.target = self; m.addItem(i)
        }
        if m.items.isEmpty { let i = NSMenuItem(title: "No Recent Files", action: nil, keyEquivalent: ""); i.isEnabled = false; m.addItem(i) }
    }

    // MARK: Menu bar

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        typealias C = MainWindowController
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""); i.submenu = m
            main.addItem(i)
            return m
        }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ f: NSEvent.ModifierFlags = .command, tag: Int = 0, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = f; i.tag = tag; i.target = target
            return i
        }
        let sep = { NSMenuItem.separator() }
        _ = menu("Tarteesh", [
            item("About Tarteesh", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), sep(),
            item("Hide Tarteesh", #selector(NSApplication.hide(_:)), "h"), item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))), sep(), item("Quit Tarteesh", #selector(NSApplication.terminate(_:)), "q"),
        ])
        let recentItem = item("Open Recent", nil); recentItem.submenu = recent; recent.delegate = self
        _ = menu("File", [
            item("New Window", #selector(newDocument), "n", target: self), item("Open…", #selector(openDocument), "o", target: self), recentItem, sep(),
            item("Save Project", #selector(C.saveDocument), "s"), item("Save Project As…", #selector(C.saveDocumentAs), "s", [.command, .shift]), item("Export…", #selector(C.exportArtwork), "e"), sep(),
            item("Close", #selector(NSWindow.performClose(_:)), "w"),
        ])
        _ = menu("Edit", [
            item("Undo", #selector(C.undoEdit), "z"), item("Redo", #selector(C.redoEdit), "z", [.command, .shift]), sep(),
            item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Delete", #selector(C.deleteItems)), sep(),
            item("Select All", #selector(C.selectEverything), "a"), item("Deselect", #selector(C.deselectEverything), "a", [.command, .shift]),
        ])
        _ = menu("Path", [
            item("Make Smooth", #selector(C.makeSmooth), "1", [.command, .option]), item("Make Symmetrical", #selector(C.makeSymmetric), "2", [.command, .option]), item("Make Corner", #selector(C.makeCorner), "3", [.command, .option]), sep(),
            item("Even Out Selected Anchors", #selector(C.evenOut), "e", [.command, .option]), sep(), item("Discard Hand Edits", #selector(C.refineAgain)),
        ])
        _ = menu("Go", [item("Home", #selector(C.showHome), "0", [.command, .shift]), item("Single Artwork", #selector(C.showSingle), "1", [.command, .shift]), item("Batch Processing", #selector(C.showBatch), "2", [.command, .shift])])
        _ = menu("View", CompareMode.allCases.enumerated().map { item($1.title, #selector(C.setMode), "\($0 + 1)", tag: $0) } + [
            sep(), item("Zoom In", #selector(C.zoomIn), "+"), item("Zoom Out", #selector(C.zoomOut), "-"), item("Fit Artwork", #selector(C.zoomFit), "0"), item("Actual Pixels", #selector(C.zoomActual), "0", [.command, .option]), sep(),
            item("Anchors", #selector(C.toggleAnchors), "y"), item("Handles", #selector(C.toggleHandles), "y", [.command, .shift]), item("Path Outlines", #selector(C.toggleOutlines), "u"),
            item("Pixel Grid", #selector(C.toggleGrid), "'"), item("Edge Shift", #selector(C.toggleShift), "d"), item("Edge Inspector", #selector(C.toggleLoupe), "l"),
        ])
        NSApp.windowsMenu = menu("Window", [item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])])
        NSApp.helpMenu = menu("Help", [item("Keyboard Shortcuts", #selector(C.showShortcuts), "/")])
        return main
    }
}
