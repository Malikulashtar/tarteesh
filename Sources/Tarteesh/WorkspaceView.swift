import SwiftUI
import AppKit
import TarteeshCore

struct WorkspaceView: View {
    @ObservedObject var model: Workspace
    let app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            TopBar(model: model, app: app)
            HStack(spacing: 0) {
                LeftPanel(model: model)
                Rectangle().fill(Color.tLine).frame(width: 1)
                ToolStrip(model: model)
                Rectangle().fill(Color.tLine).frame(width: 1)
                ZStack {
                    CanvasHost(model: model)
                    if model.source == nil && model.batchItem == nil { Welcome(model: model) }
                }
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Color.tLine).frame(width: 1)
                RightPanel(model: model)
            }
            StatusBar(model: model)
        }
        .background(Color.tCanvas)
        .preferredColorScheme(.dark)
        .tint(Color.tGold)
        .sheet(isPresented: Binding(get: { model.pending != nil }, set: { if !$0 { model.pending = nil } })) { if let p = model.pending { PagePicker(model: model, pending: p) } }
        .sheet(isPresented: $model.showShortcuts) { Shortcuts { model.showShortcuts = false } }
        .alert("Tarteesh", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) { Button("OK") { model.error = nil } } message: { Text(model.error ?? "") }
    }
}

private struct TopBar: View {
    @ObservedObject var model: Workspace
    let app: AppModel
    var body: some View {
        HStack(spacing: 14) {
            if let item = model.batchItem { BatchReturn(app: app, batch: app.batch, item: item) } else { ScreenTabs(app: app) }
            Spacer(minLength: 10)
            ChoiceRow(items: CompareMode.allCases.map { ($0, $0.title) }, selected: model.view.mode) { model.view.mode = $0 }.frame(minWidth: 330, maxWidth: 430)
            if model.view.mode == .overlay {
                Slider(value: $model.view.overlayOpacity, in: 0.1...1) { Text("Scan strength") }.labelsHidden().controlSize(.small).frame(width: 90).help("Strength of the scan under the refined paths")
            }
            Spacer(minLength: 10)
            HStack(spacing: 4) {
                icon("minus.magnifyingglass", "Zoom out") { model.canvas?.zoom(by: 0.8) }
                Menu {
                    Button("Fit Artwork") { model.canvas?.fit() }
                    ForEach([50, 100, 200, 400, 800, 1600], id: \.self) { z in Button("\(z) %") { model.canvas?.zoom(to: Double(z) / 100) } }
                } label: { Text("\(Int((model.zoom * 100).rounded())) %").font(.system(size: 11.5).monospacedDigit()) }
                    .menuStyle(.borderlessButton).frame(width: 72)
                icon("plus.magnifyingglass", "Zoom in") { model.canvas?.zoom(by: 1.25) }
                icon("grid", "Pixel grid", on: model.view.grid) { model.view.grid.toggle() }
                icon("rectangle.and.text.magnifyingglass", "Edge inspector: before and after under the pointer (L)", on: model.view.loupe) { model.view.loupe.toggle() }
            }
        }
        .padding(.horizontal, 16).frame(height: 46)
        .background(Color.tPanel)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.tLine).frame(height: 1) }
    }
    private func icon(_ name: String, _ help: String, on: Bool = false, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Image(systemName: name).font(.system(size: 13)).foregroundStyle(on ? Color.tGold : Color.tText).frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.tRaised : Color.clear)).contentShape(Rectangle())
        }.buttonStyle(.plain).help(help).accessibilityLabel(help)
    }
}

private struct ToolStrip: View {
    @ObservedObject var model: Workspace
    private let groups: [[Tool]] = [[.select, .node, .addNode, .removeNode], [.protect, .refine], [.workArea, .hand, .zoom]]
    var body: some View {
        VStack(spacing: 3) {
            ForEach(0..<groups.count, id: \.self) { g in
                if g > 0 { Rectangle().fill(Color.tLine).frame(width: 22, height: 1).padding(.vertical, 6) }
                ForEach(groups[g]) { t in
                    let on = model.tool == t
                    Button { model.tool = t } label: {
                        Image(systemName: t.symbol).font(.system(size: 14)).foregroundStyle(on ? Color.tCanvas : Color.tText).frame(width: 32, height: 30)
                            .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.tGold : Color.clear)).contentShape(Rectangle())
                    }.buttonStyle(.plain).help("\(t.title) (\(t.key))").accessibilityLabel(t.title).accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            if model.tool == .protect || model.tool == .refine {
                VStack(spacing: 4) {
                    Button { model.brushRadius = min(2000, model.brushRadius * 1.25) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Larger brush (.)")
                    Text("\(Int(model.brushRadius))").font(.system(size: 10).monospacedDigit()).foregroundStyle(Color.tDim)
                    Button { model.brushRadius = max(3, model.brushRadius * 0.8) } label: { Image(systemName: "minus") }.buttonStyle(.plain).help("Smaller brush (,)")
                }.foregroundStyle(Color.tText).padding(.top, 10)
            }
            Spacer()
        }
        .padding(.vertical, 10).frame(width: 44).background(Color.tPanel)
    }
}

private struct StatusBar: View {
    @ObservedObject var model: Workspace
    var body: some View {
        HStack(spacing: 10) {
            if let b = model.busy {
                ProgressView(value: min(1, max(0, b.fraction))).progressViewStyle(.linear).frame(width: 150).controlSize(.small)
                Text(b.title).foregroundStyle(Color.tText)
                Button("Cancel") { model.cancelProcessing() }.buttonStyle(.plain).foregroundStyle(Color.tGold)
            } else if model.source != nil {
                Text(hint).foregroundStyle(Color.tDim)
            } else { Text("Everything stays on this Mac.").foregroundStyle(Color.tDim) }
            Spacer()
            if let d = model.doc, !d.edited.isEmpty { Text(d.edited.count == 1 ? "1 element edited by hand" : "\(d.edited.count) elements edited by hand").foregroundStyle(Color.tDim) }
        }
        .font(.system(size: 11)).padding(.horizontal, 16).frame(height: 28)
        .background(Color.tPanel)
        .overlay(alignment: .top) { Rectangle().fill(Color.tLine).frame(height: 1) }
    }
    private var hint: String {
        switch model.tool {
        case .select: return "Click a letter to select it, double-click to zoom in. [ and ] step through the pieces."
        case .node: return "Drag anchors and handles. Double-click a line to add an anchor, or an anchor to switch smooth and corner. Option-drag breaks a handle free."
        case .addNode: return "Click a path to add an anchor. The curve keeps its shape."
        case .removeNode: return "Click an anchor to remove it. The curve is refitted through the gap."
        case .hand: return "Drag to pan. Hold Space to pan with any tool."
        case .zoom: return "Click to zoom in, Option-click to zoom out."
        case .protect: return "Paint where the original edge should be left as it is."
        case .refine: return "Paint where the edge should be smoothed further."
        case .workArea: return "Drag around the calligraphy to leave out borders and ornaments."
        }
    }
}

private struct Welcome: View {
    @ObservedObject var model: Workspace
    var body: some View {
        VStack(spacing: 14) {
            Text("ترتيش").font(.custom("DecoType Naskh", size: 76)).foregroundStyle(Color.tGold)
            Text("Drop a scan of your calligraphy here").font(.system(size: 17, weight: .medium)).foregroundStyle(Color.tText)
            Text("TIFF, PNG, JPEG, PDF, or an SVG trace that needs cleaner curves").font(.system(size: 12)).foregroundStyle(Color.tDim)
            Button("Choose a File…") { NSApp.sendAction(#selector(MainWindowController.openArtwork(_:)), to: nil, from: nil) }.buttonStyle(SmallButton(prominent: true)).padding(.top, 6)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onDrop(of: [.fileURL], isTargeted: nil) { items in
            guard let first = items.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                if let url { DispatchQueue.main.async { MainActor.assumeIsolated { model.open(url) } } }
            }
            return true
        }
    }
}

private struct PagePicker: View {
    let model: Workspace
    let pending: PendingImport
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose a page").font(.system(size: 15, weight: .semibold))
            Text("\(pending.url.lastPathComponent) has \(pending.pageCount) pages.").font(.system(size: 12)).foregroundStyle(Color.tDim)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                    ForEach(0..<pending.pageCount, id: \.self) { i in
                        Button { model.load(pending, page: i) } label: {
                            VStack(spacing: 6) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 6).fill(.white)
                                    if let t = pending.thumbnail(i, size: 160) { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).padding(8) }
                                }.frame(height: 110)
                                Text("Page \(i + 1)").font(.system(size: 11.5)).foregroundStyle(Color.tText)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("Page \(i + 1)")
                    }
                }.padding(2)
            }
            HStack { Spacer(); Button("Cancel") { model.pending = nil }.buttonStyle(SmallButton()).keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(width: 780, height: 540).background(Color.tPanel).preferredColorScheme(.dark)
    }
}

private struct Shortcuts: View {
    let close: () -> Void
    private let rows: [(String, String)] = Tool.allCases.map { ($0.key, $0.title) } + [
        ("Space + drag", "Pan"), ("⌘ + scroll, pinch", "Zoom"), ("[  ]", "Previous or next piece"), ("L", "Edge inspector"), (",  .", "Brush size"),
        ("Arrow keys", "Nudge selected anchors (Shift for 10×)"), ("A, then double-click a line", "Add an anchor"), ("Delete", "Remove anchors or elements"), ("Option + drag handle", "Break a smooth anchor"), ("⌘1 to ⌘5", "Comparison views"),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard shortcuts").font(.system(size: 15, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 7) {
                ForEach(0..<rows.count, id: \.self) { i in GridRow { Text(rows[i].0).foregroundStyle(Color.tGold); Text(rows[i].1).foregroundStyle(Color.tText) }.font(.system(size: 12)) }
            }
            HStack { Spacer(); Button("Done", action: close).buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.defaultAction) }
        }
        .padding(22).frame(width: 440).background(Color.tPanel).preferredColorScheme(.dark)
    }
}
