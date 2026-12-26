import SwiftUI
import AppKit
import TarteeshCore

// MARK: Left panel — the scan

struct LeftPanel: View {
    @ObservedObject var model: Workspace
    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                original
                presets
                scan
                fidelity
            }
        }
        .scrollIndicators(.never)
        .frame(width: 262)
        .background(Color.tPanel)
    }

    private var original: some View {
        PanelSection("Original") {
            if let s = model.source {
                Image(decorative: s.levels.last!, scale: 2).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity, maxHeight: 128)
                    .padding(6).background(RoundedRectangle(cornerRadius: 6).fill(Color.white))
                Text(s.recipe.fileName).font(.system(size: 11.5)).foregroundStyle(Color.tText).lineLimit(1).truncationMode(.middle)
                Text("\(grouped(s.width)) × \(grouped(s.height)) px, \(Int(s.dpi.rounded())) dpi").font(.system(size: 11)).foregroundStyle(Color.tDim).monospacedDigit()
            }
            HStack(spacing: 8) {
                if model.batchItem == nil { Button("Import…") { NSApp.sendAction(#selector(MainWindowController.openArtwork(_:)), to: nil, from: nil) }.buttonStyle(SmallButton(prominent: model.source == nil)) }
                if model.doc?.region != nil {
                    Button("Clear Work Area") { model.beginChange("Clear Work Area"); model.setScan { $0.region = nil } }.buttonStyle(SmallButton())
                }
            }
        }
    }

    private var presets: some View {
        PanelSection("Preset") {
            ChoiceRow(items: Preset.allCases.map { ($0, $0.title) }, selected: model.doc?.preset) { model.apply($0) }
            Text(model.doc?.preset?.summary ?? "Custom settings.").font(.system(size: 11)).foregroundStyle(Color.tDim).fixedSize(horizontal: false, vertical: true)
        }
        .disabled(model.doc == nil)
    }

    private var scan: some View {
        let s = model.doc?.scan ?? ScanSettings()
        return PanelSection("Reading the ink") {
            LabelledSlider(title: "Ink threshold", help: "Where paper ends and ink begins. Lower picks up faint ink, higher trims soft edges.", value: s.threshold, range: 0.15...0.85,
                           begin: { model.beginChange("Ink Threshold") }) { v in model.setScan { $0.scan.threshold = v } }
            LabelledSlider(title: "Noise removal", help: "Drops isolated specks and pinholes up to this size, measured against your pen width. Dots and tashkeel are far larger.", value: s.noiseRemoval,
                           begin: { model.beginChange("Noise Removal") }) { v in model.setScan { $0.scan.noiseRemoval = v } }
            LabelledSlider(title: "Paper grain", help: "Calms grainy paper without moving the ink edge. Leave at 0 for clean scans.", value: s.denoise,
                           begin: { model.beginChange("Paper Grain") }) { v in model.setScan { $0.scan.denoise = v } }
            SwitchRow(title: "Even out lighting", help: "Corrects shading and yellowed paper.", on: s.evenLighting) { v in model.beginChange("Even Out Lighting"); model.setScan { $0.scan.evenLighting = v } }
            ChoiceRow(items: [(InkPolarity.automatic, "Auto"), (.dark, "Dark ink"), (.light, "Light ink")], selected: s.polarity) { v in model.beginChange("Ink Colour"); model.setScan { $0.scan.polarity = v } }
        }
        .disabled(model.doc == nil)
    }

    @ViewBuilder private var fidelity: some View {
        if let d = model.doc, d.report.elements > 0 {
            let r = d.report
            PanelSection("Compared with the original") {
                ValueRow(title: "Edge points → anchors", value: "\(grouped(r.rawPoints)) → \(grouped(r.anchors))")
                ValueRow(title: "Typical edge shift", value: "\(points(r.meanShift, 2)) px")
                ValueRow(title: "Largest edge shift", value: "\(points(r.maxShift, 2)) px")
                ValueRow(title: "Pen width", value: "\(points(r.penWidth)) px")
                ValueRow(title: "Inked area", value: String(format: "%+.2f %%", r.areaChange * 100))
                ValueRow(title: "Pieces / counters", value: "\(grouped(r.elements)) / \(grouped(r.counters))")
                ValueRow(title: "Specks left out", value: grouped(r.specksRemoved))
                SwitchRow(title: "Show edge shift on artwork", help: "Colours every edge by how far it moved: green barely, red the most.", on: model.view.shiftMap) { model.view.shiftMap = $0 }
                SwitchRow(title: "Circle specks left out", help: "Click a circled speck with the selection tool to keep it.", on: model.view.removedSpecks) { model.view.removedSpecks = $0 }
            }
        }
    }
}

// MARK: Right panel — curves, paths, export

struct RightPanel: View {
    @ObservedObject var model: Workspace
    @State private var askForSelection = false
    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                curves
                anchors
                if !model.nodes.isEmpty || !model.selection.isEmpty { selection }
                appearance
                export
            }
        }
        .scrollIndicators(.never)
        .frame(width: 274)
        .background(Color.tPanel)
        .disabled(model.doc == nil)
    }

    private var r: RefineSettings { model.doc?.refine ?? RefineSettings() }
    private func slider(_ title: String, _ help: String, _ key: WritableKeyPath<RefineSettings, Double>) -> LabelledSlider {
        LabelledSlider(title: title, help: help, value: r[keyPath: key], begin: { model.beginChange(title) }) { v in model.setRefine { $0[keyPath: key] = v } }
    }

    private var curves: some View {
        PanelSection("Curves") {
            slider("Curve smoothness", "Longer ripples along the edge are treated as roughness as this goes up.", \.curveSmoothness)
            slider("Shape preservation", "Limits how far any part of the edge may move. Higher keeps closer to the scan.", \.shapePreservation)
            slider("Detail preservation", "Higher keeps small features that stand out from the edge around them.", \.detailPreservation)
            slider("Stroke straightness", "Draws strokes in one sweep and irons out wobbles, flat spots and elbows. Higher goes further. A lean or a bow is kept.", \.strokeStraightness)
            slider("Corner rounding", "Rounds the tips of strokes and dots. 25 is the light rounding of a cut nib, 0 leaves them pointed. Joins stay sharp.", \.cornerRounding)
            slider("Corner sensitivity", "Higher keeps gentler turns as sharp corners.", \.cornerSensitivity)
            if let d = model.doc, !d.strokes.isEmpty {
                Button("Clear Brushwork (\(d.strokes.count))") { model.clearStrokes() }.buttonStyle(SmallButton())
            }
        }
    }

    private var anchors: some View {
        PanelSection("Anchors and handles") {
            slider("Anchor point reduction", "Fewer anchors as this goes up, while the curve still follows the refined edge.", \.anchorReduction)
            slider("Handle optimization", "Balances handles so the curve flows evenly through smooth anchors.", \.handleOptimization)
            LabelledSlider(title: "Stroke thickness", help: "Thickens or thins every stroke. 0 leaves them as written.", value: r.strokeThickness, range: -8...8,
                           text: { abs($0) < 0.05 ? "As written" : String(format: "%+.1f px", $0) }, begin: { model.beginChange("Stroke Thickness") }) { v in
                model.setRefine { $0.strokeThickness = abs(v) < 0.25 ? 0 : v }
            }
            extrema
            if let d = model.doc, d.report.anchors > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    legend("Symmetrical", d.report.symmetric, .symmetric)
                    legend("Smooth", d.report.smooth, .smooth)
                    legend("Corner", d.report.corners, .corner)
                    legend("Cusp or terminal", d.report.cusps, .cusp)
                    if model.view.extrema { legend("On an extremum", d.report.extrema ?? 0, .smooth, Theme.extremum) }
                    if model.view.between { legend("In between", between(d), .smooth, Theme.between) }
                }.padding(.top, 2)
            }
            SwitchRow(title: "Show anchors", on: model.view.anchors) { model.view.anchors = $0 }
            SwitchRow(title: "Show handles", on: model.view.handles) { model.view.handles = $0 }
            SwitchRow(title: "Show path outlines", on: model.view.outlines) { model.view.outlines = $0 }
            SwitchRow(title: "Show points in the original", help: "Marks every edge point in the scan, to compare with the refined anchors.", on: model.view.scanPoints) { model.view.scanPoints = $0 }
        }
    }

    static let extremaHelp = "Redraws each letter in clean single sweeps, with anchors on its corners and at the leftmost, rightmost, highest and lowest point of every curve. Bumps are smoothed over and worn ends completed."

    private var extrema: some View {
        VStack(alignment: .leading, spacing: 9) {
            SwitchRow(title: "Nodes on extrema", help: Self.extremaHelp, on: r.addExtrema) { v in model.beginChange("Extremum Nodes"); model.setRefine { $0.addExtrema = v } }
            Group {
                ChoiceRow(items: [(false, "All contours"), (true, "Selected paths")], selected: model.doc?.extremaOnly != nil) { v in
                    askForSelection = v && model.selection.isEmpty && model.doc?.extremaOnly == nil
                    if !(v && model.doc?.extremaOnly != nil) { model.setExtremaScope(selected: v) }
                }
                if let only = model.doc?.extremaOnly, !model.selection.isEmpty, model.selection != only {
                    Button("Use the Current Selection") { model.setExtremaScope(selected: true) }.buttonStyle(SmallButton())
                }
            }
            .disabled(!r.addExtrema).opacity(r.addExtrema ? 1 : 0.45)
            Text(extremaNote).font(.system(size: 11)).foregroundStyle(Color.tDim).fixedSize(horizontal: false, vertical: true)
            SwitchRow(title: "Show extrema nodes", help: "Marks anchors that sit on an extremum in green.", on: model.view.extrema) { model.view.extrema = $0 }
            SwitchRow(title: "Show in-between nodes", help: "Marks anchors that sit neither on an extremum nor at a corner or tip in orange. Long S-shaped strokes sometimes need one.", on: model.view.between) { model.view.between = $0 }
        }
        .padding(11).background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04))).padding(.horizontal, -5)
    }
    private var extremaNote: String {
        guard let d = model.doc, r.addExtrema else { return "Off. The scan is followed more closely, bumps included, with anchors wherever they fit." }
        if askForSelection && model.selection.isEmpty { return "Select one or more pieces on the artwork first, then choose this again." }
        let s = "\(grouped(d.report.extrema ?? 0)) nodes on extrema, \(grouped(d.report.corners + d.report.cusps + (d.report.tips ?? 0))) on corners and tips, \(grouped(between(d))) in between."
        guard let only = d.extremaOnly else { return s }
        return "On \(only.count) chosen \(only.count == 1 ? "piece" : "pieces"). " + s
    }
    private func between(_ d: DocState) -> Int { max(0, d.report.smooth + d.report.symmetric - (d.report.extrema ?? 0) - (d.report.tips ?? 0)) }

    private func legend(_ title: String, _ n: Int, _ kind: NodeKind, _ fill: NSColor? = nil) -> some View {
        HStack(spacing: 8) {
            NodeMark(kind: kind, fill: fill).frame(width: 14, height: 14)
            Text(title).foregroundStyle(Color.tDim)
            Spacer()
            Text(grouped(n)).monospacedDigit().foregroundStyle(Color.tText)
        }.font(.system(size: 11.5))
    }

    private var selection: some View {
        PanelSection("Selection") {
            if !model.nodes.isEmpty {
                Text(model.nodes.count == 1 ? "1 anchor" : "\(model.nodes.count) anchors").font(.system(size: 11.5)).foregroundStyle(Color.tDim)
                HStack(spacing: 6) {
                    convert("Smooth", .smooth); convert("Symmetrical", .symmetric); convert("Corner", .corner)
                }
                HStack(spacing: 6) {
                    Button("Even Out") { model.smoothSelected() }.buttonStyle(SmallButton()).help("Relaxes the selected smooth anchors into a more even curve.")
                    Button("Remove") { model.deleteSelection() }.buttonStyle(SmallButton()).help("Removes the anchors and refits the curve through the gap.")
                }
            } else {
                Text(model.selection.count == 1 ? "1 element" : "\(model.selection.count) elements").font(.system(size: 11.5)).foregroundStyle(Color.tDim)
                HStack(spacing: 6) {
                    Button("Edit Anchors") { model.tool = .node }.buttonStyle(SmallButton())
                    Button("Delete") { model.deleteSelection() }.buttonStyle(SmallButton())
                }
            }
            if let d = model.doc, !d.edited.isDisjoint(with: model.selection) {
                Button("Discard Hand Edits") { model.refineAgain() }.buttonStyle(SmallButton()).help("Redraws the selection from the scan with the current settings.")
            }
        }
    }
    private func convert(_ t: String, _ k: NodeKind) -> some View { Button(t) { model.convertSelected(to: k) }.buttonStyle(SmallButton()) }

    private var appearance: some View {
        PanelSection("Colour") {
            HStack {
                Text(model.selection.isEmpty ? "Ink, all elements" : "Ink, selected").font(.system(size: 11.5)).foregroundStyle(Color.tText)
                Spacer()
                ColorPicker("Ink", selection: Binding(get: { model.currentFill.color }, set: { model.setFill(RGBA($0)) }), supportsOpacity: false).labelsHidden()
            }
            HStack {
                Text("Background").font(.system(size: 11.5)).foregroundStyle(Color.tText)
                Spacer()
                if model.doc?.art.background != nil { Button("Transparent") { model.setBackground(nil) }.buttonStyle(SmallButton()) } else { Text("Transparent").font(.system(size: 11)).foregroundStyle(Color.tDim) }
                ColorPicker("Background", selection: Binding(get: { (model.doc?.art.background ?? .white).color }, set: { model.setBackground(RGBA($0)) }), supportsOpacity: false).labelsHidden()
            }
            if let c = model.analysis?.inkColor, c.r + c.g + c.b > 0.25 { Button("Use the Ink Colour in the Scan") { model.useInkColour() }.buttonStyle(SmallButton()) }
            SwitchRow(title: "Checkerboard for transparency", on: model.view.checkerboard) { model.view.checkerboard = $0 }
        }
    }

    private var export: some View {
        let e = model.doc?.export ?? ExportSettings()
        func set(_ f: (inout ExportSettings) -> Void) { guard var d = model.doc else { return }; f(&d.export); model.doc = d }
        return PanelSection("Export") {
            ChoiceRow(items: ExportFormat.allCases.map { ($0, $0.title) }, selected: e.format) { v in set { $0.format = v } }
            if let art = model.doc?.art {
                let f = Exporter.frame(art, crop: e.cropToArtwork)
                if e.format == .png {
                    let (w, h) = Exporter.pngSize(art, e)
                    HStack {
                        Text("Width").font(.system(size: 11.5)).foregroundStyle(Color.tText)
                        Spacer()
                        TextField("Width", value: Binding(get: { w }, set: { v in set { $0.pngWidth = max(1, min(60000, v)) } }), format: .number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width: 78).multilineTextAlignment(.trailing)
                        Text("px").font(.system(size: 11)).foregroundStyle(Color.tDim)
                    }
                    HStack {
                        Text("Resolution").font(.system(size: 11.5)).foregroundStyle(Color.tText)
                        Spacer()
                        Picker("Resolution", selection: Binding(get: { e.pngDPI }, set: { v in set { $0.pngDPI = v } })) { ForEach([300.0, 600, 1200], id: \.self) { Text("\(Int($0)) dpi").tag($0) } }.labelsHidden().frame(width: 100)
                    }
                    Text("\(grouped(w)) × \(grouped(h)) px, prints at \(points(Double(w) / e.pngDPI * 25.4, 0)) × \(points(Double(h) / e.pngDPI * 25.4, 0)) mm").font(.system(size: 11)).foregroundStyle(Color.tDim)
                } else {
                    Text("Vector, \(points(f.width / art.dpi * 25.4)) × \(points(f.height / art.dpi * 25.4)) mm").font(.system(size: 11)).foregroundStyle(Color.tDim)
                }
            }
            if e.format == .svg { SwitchRow(title: "Separate path for each piece", help: "Off joins everything into one compound path.", on: e.svg.separateElements) { v in set { $0.svg.separateElements = v } } }
            SwitchRow(title: "Trim to artwork", on: e.cropToArtwork) { v in set { $0.cropToArtwork = v } }
            if model.doc?.art.background != nil { SwitchRow(title: "Include background", on: e.includeBackground) { v in set { $0.includeBackground = v } } }
            Button { NSApp.sendAction(#selector(MainWindowController.exportArtwork(_:)), to: nil, from: nil) } label: { Text("Export \(e.format.title)…").frame(maxWidth: .infinity) }
                .buttonStyle(SmallButton(prominent: true)).disabled(model.doc?.art.elements.isEmpty ?? true)
        }
    }
}

/// The marker used for an anchor type on the canvas.
struct NodeMark: View {
    let kind: NodeKind
    var fill: NSColor?
    var body: some View {
        let blue = Color(nsColor: Theme.path)
        ZStack {
            switch kind {
            case .symmetric:
                Circle().stroke(blue.opacity(0.7), lineWidth: 1).frame(width: 13, height: 13)
                Circle().fill(.white).overlay(Circle().stroke(blue, lineWidth: 1.4)).frame(width: 7, height: 7)
            case .smooth: Circle().fill(fill.map { Color(nsColor: $0) } ?? .white).overlay(Circle().stroke(fill == nil ? blue : .white, lineWidth: 1.4)).frame(width: 8, height: 8)
            case .corner: Rectangle().fill(.white).overlay(Rectangle().stroke(blue, lineWidth: 1.4)).frame(width: 7.5, height: 7.5)
            case .cusp: Rectangle().fill(.white).overlay(Rectangle().stroke(blue, lineWidth: 1.4)).frame(width: 7, height: 7).rotationEffect(.degrees(45))
            }
        }
    }
}
