import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TarteeshCore

/// The window: home, one artwork, a batch, or one file of the batch.
struct RootView: View {
    @ObservedObject var app: AppModel
    var body: some View {
        Group {
            switch app.screen {
            case .home: HomeView(app: app)
            case .single: WorkspaceView(model: app.single, app: app).id("single")
            case .batch: BatchView(app: app, batch: app.batch)
            case .inspect: WorkspaceView(model: app.inspector, app: app).id("inspect")
            }
        }
        .background(Color.tCanvas).preferredColorScheme(.dark).tint(Color.tGold)
    }
}

/// Name and workspace switch at the left of every top bar.
struct ScreenTabs: View {
    @ObservedObject var app: AppModel
    var body: some View {
        HStack(spacing: 16) {
            Button { app.show(.home) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("ترتيش").font(.custom("DecoType Naskh", size: 23)).foregroundStyle(Color.tGold)
                    Text("Tarteesh").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.tText)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Tarteesh home")
            tab("Single artwork", .single)
            tab("Batch processing", .batch)
        }
    }
    private func tab(_ t: String, _ s: Screen) -> some View {
        let on = app.screen == s
        return Button { app.show(s) } label: {
            Text(t).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color.tText : Color.tDim)
                .padding(.vertical, 6).overlay(alignment: .bottom) { if on { Rectangle().fill(Color.tGold).frame(height: 2) } }.contentShape(Rectangle())
        }.buttonStyle(.plain).fixedSize().accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Shown in place of the tabs while a file of the batch is open.
struct BatchReturn: View {
    let app: AppModel
    @ObservedObject var batch: BatchModel
    @ObservedObject var item: BatchItem
    var body: some View {
        let list = batch.shown.contains { $0 === item } ? batch.shown : batch.items
        HStack(spacing: 8) {
            Button("‹ Back to Batch") { app.show(.batch) }.buttonStyle(SmallButton())
            Button("‹") { app.step(-1) }.buttonStyle(SmallButton()).help("Previous file").accessibilityLabel("Previous file").disabled(list.count < 2)
            Text("\((list.firstIndex { $0 === item } ?? 0) + 1) of \(list.count)").font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.tText).fixedSize()
            Button("›") { app.step(1) }.buttonStyle(SmallButton()).help("Next file").accessibilityLabel("Next file").disabled(list.count < 2)
            Button("Use Batch Settings") { app.reprocessInspected() }.buttonStyle(SmallButton()).help("Drops this file’s own settings and edits, and refines it with the settings for all files.")
        }
    }
}

private struct BarBackground: ViewModifier {
    func body(content: Content) -> some View {
        content.background(Color.tPanel).overlay(alignment: .bottom) { Rectangle().fill(Color.tLine).frame(height: 1) }
    }
}

// MARK: Home

private struct HomeView: View {
    let app: AppModel
    var body: some View {
        VStack(spacing: 0) {
            HStack { ScreenTabs(app: app); Spacer() }.padding(.horizontal, 16).frame(height: 46).modifier(BarBackground())
            Spacer()
            Text("What would you like to refine?").font(.system(size: 25, weight: .medium)).foregroundStyle(Color.tText)
            HStack(spacing: 22) {
                way("Single artwork", "Refine one piece closely, with anchors, handles and brushes.", .single) { SinglePicture() }
                way("Batch processing", "Add many PNG files, process them all, and get one SVG for each.", .batch) { BatchPicture() }
            }.padding(.top, 32)
            Spacer(); Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: nil) { take($0) { u in
            if u.count > 1 || u.first?.hasDirectoryPath == true { app.show(.batch); app.batch.add(u) } else if let f = u.first { app.show(.single); app.single.open(f) }
        } }
    }
    private func way<P: View>(_ title: String, _ text: String, _ to: Screen, @ViewBuilder _ picture: () -> P) -> some View {
        Button { app.show(to) } label: {
            VStack(alignment: .leading, spacing: 0) {
                picture().frame(height: 220).frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.tText)
                    Text(text).font(.system(size: 13)).foregroundStyle(Color.tDim).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }.padding(20)
            }
            .frame(width: 420).background(Color.tPanel).clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.tLine)).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

/// A pen-cut stroke with its anchors and one pair of handles.
private struct SinglePicture: View {
    var body: some View {
        Canvas { c, size in
            c.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            let k = min(size.width / 520, size.height / 400) * 0.86, dx = (size.width - 480 * k) / 2, dy = (size.height - 440 * k) / 2
            func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: (x - 250) * k + dx, y: (y - 300) * k + dy) }
            var s = Path()
            s.move(to: p(640, 300)); s.addLine(to: p(706, 352))
            s.addCurve(to: p(560, 692), control1: p(748, 470), control2: p(700, 612))
            s.addCurve(to: p(262, 700), control1: p(470, 742), control2: p(356, 748))
            s.addLine(to: p(286, 668))
            s.addCurve(to: p(574, 590), control1: p(400, 690), control2: p(500, 664))
            s.addCurve(to: p(640, 300), control1: p(646, 516), control2: p(664, 410)); s.closeSubpath()
            var d = Path()
            d.addLines([p(430, 318), p(504, 372), p(452, 450), p(376, 394)]); d.closeSubpath()
            let blue = Color(nsColor: Theme.path)
            for q in [s, d] { c.fill(q, with: .color(.black)); c.stroke(q, with: .color(blue), lineWidth: 1.4) }
            var h = Path(); h.move(to: p(700, 612)); h.addLine(to: p(470, 742)); c.stroke(h, with: .color(blue), lineWidth: 1)
            for q in [p(700, 612), p(470, 742)] { c.fill(Path(ellipseIn: CGRect(x: q.x - 3, y: q.y - 3, width: 6, height: 6)), with: .color(blue)) }
            for (q, round) in [(p(640, 300), false), (p(706, 352), false), (p(560, 692), true), (p(262, 700), false), (p(286, 668), false), (p(574, 590), true), (p(430, 318), false), (p(504, 372), false), (p(452, 450), false), (p(376, 394), false)] {
                let r = CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8), m = round ? Path(ellipseIn: r) : Path(r)
                c.fill(m, with: .color(.white)); c.stroke(m, with: .color(blue), lineWidth: 1.5)
            }
        }.accessibilityHidden(true)
    }
}

private struct BatchPicture: View {
    private let words = ["نور", "سلام", "حق", "رحمة", "علم", "صبر"]
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            ForEach(words, id: \.self) { w in
                Text(w).font(.custom("Diwan Thuluth", size: 34)).foregroundStyle(.black).frame(maxWidth: .infinity).frame(height: 86)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.white))
            }
        }
        .padding(18).frame(maxHeight: .infinity).background(Color(white: 0.91)).accessibilityHidden(true)
    }
}

/// Collects dropped file addresses, then hands them over together.
@MainActor
private func take(_ items: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) -> Bool {
    let group = DispatchGroup(), lock = NSLock()
    final class Box: @unchecked Sendable { var urls: [URL] = [] }
    let box = Box()
    for i in items where i.canLoadObject(ofClass: URL.self) {
        group.enter()
        _ = i.loadObject(ofClass: URL.self) { u, _ in
            if let u { lock.lock(); box.urls.append(u); lock.unlock() }
            group.leave()
        }
    }
    group.notify(queue: .main) { MainActor.assumeIsolated { if !box.urls.isEmpty { done(box.urls) } } }
    return true
}

// MARK: Batch

private struct BatchView: View {
    let app: AppModel
    @ObservedObject var batch: BatchModel
    var body: some View {
        VStack(spacing: 0) {
            HStack { ScreenTabs(app: app); Spacer() }.padding(.horizontal, 16).frame(height: 46).modifier(BarBackground())
            BatchBar(app: app, batch: batch).modifier(BarBackground())
            HStack(spacing: 0) {
                gallery.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.tCanvas)
                Rectangle().fill(Color.tLine).frame(width: 1)
                BatchPanel(batch: batch)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { take($0) { batch.add($0) } }
        .sheet(item: $batch.report) { r in ReportView(report: r, close: { batch.report = nil }, clear: {
            batch.report = nil
            // A question can only appear once the report has gone.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { batch.askToClear() } }
        }) }
        .alert("Clear this batch?", isPresented: $batch.asksToClear) {
            Button("Clear Batch", role: .destructive) { batch.clear() }
            Button("Keep It", role: .cancel) {}
        } message: { Text(batch.clearWarning) }
    }

    @ViewBuilder private var gallery: some View {
        if batch.items.isEmpty {
            VStack(spacing: 12) {
                Text("Drop your PNG files here").font(.system(size: 18, weight: .medium)).foregroundStyle(Color.tText)
                Text("Fifty or more at once is fine. Your originals are never changed.").font(.system(size: 12)).foregroundStyle(Color.tDim)
                Button("Choose Files…") { batch.chooseFiles(in: app.window) }.buttonStyle(SmallButton(prominent: true))
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 188), spacing: 16)], spacing: 16) {
                    ForEach(batch.shown) { i in
                        BatchCard(item: i, selected: batch.selection.contains(i.id), changed: batch.isChanged(i),
                                  inspect: { app.inspect(i) }, retry: { batch.run([i]) }, remove: { batch.remove([i.id]) })
                            .onTapGesture(count: 2) { app.inspect(i) }
                            .simultaneousGesture(TapGesture().onEnded {
                                let f = NSEvent.modifierFlags
                                batch.click(i, add: f.contains(.command), range: f.contains(.shift))
                            })
                    }
                }.padding(18)
            }
        }
    }
}

private struct BatchBar: View {
    let app: AppModel
    @ObservedObject var batch: BatchModel
    var body: some View {
        let n = batch.items.count, done = batch.completed, failed = batch.count(.failed), fresh = batch.fresh.count, busy = batch.phase != .idle
        VStack(spacing: 11) {
            HStack(spacing: 8) {
                Button("Add Files…") { batch.chooseFiles(in: app.window) }.buttonStyle(SmallButton(prominent: n == 0))
                if n > 0 { Button("Clear Batch") { batch.askToClear() }.buttonStyle(SmallButton()).help("Take every file off the list and start a new batch. Files on your Mac stay where they are.") }
                if !batch.selection.isEmpty { Button(batch.selection.count == n && n > 1 ? "Remove All" : "Remove Selected (\(batch.selection.count))") { batch.remove(batch.selection) }.buttonStyle(SmallButton()) }
                Spacer()
                if busy {
                    Button(batch.phase == .paused ? "Resume" : "Pause") { batch.togglePause() }.buttonStyle(SmallButton(prominent: batch.phase == .paused))
                    Button("Cancel") { batch.cancel() }.buttonStyle(SmallButton())
                } else {
                    Button(goTitle(n, fresh, failed, done)) { batch.processAll() }.buttonStyle(SmallButton(prominent: fresh > 0)).disabled(fresh == 0).opacity(fresh == 0 ? 0.45 : 1)
                    if failed > 0 { Button("Retry Failed (\(failed))") { batch.retryFailed() }.buttonStyle(SmallButton()) }
                }
                Button("Export ZIP…") { batch.exportZip(in: app.window) }.buttonStyle(SmallButton()).disabled(done == 0).opacity(done == 0 ? 0.45 : 1)
                Button("Export All as SVG…") { batch.exportToFolder(in: app.window) }.buttonStyle(SmallButton(prominent: !busy && done > 0 && fresh == 0)).disabled(done == 0).opacity(done == 0 ? 0.45 : 1)
            }
            HStack(spacing: 14) {
                ProgressView(value: batch.exporting ?? batch.fraction).progressViewStyle(.linear).tint(Color.tGold).accessibilityLabel(batch.exporting == nil ? "Batch progress" : "Export progress")
                if let e = batch.exporting { Text("Exporting, \(Int(e * 100)) %").font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.tDim) }
                else if n == 0 { Text("No files yet").font(.system(size: 12)).foregroundStyle(Color.tDim) }
                else {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(Int(batch.fraction * 100)) %").font(.system(size: 14, weight: .semibold).monospacedDigit()).foregroundStyle(Color.tText)
                        Text(detail(n, done, failed)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.tDim)
                    }.fixedSize()
                }
            }
            HStack(spacing: 4) {
                chip("All", n, nil)
                ForEach(BatchState.allCases) { s in chip(s.title, batch.count(s), s) }
                Spacer()
                Text(batch.note).font(.system(size: 12)).foregroundStyle(Color.tText).lineLimit(1)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
    }
    private func goTitle(_ n: Int, _ fresh: Int, _ failed: Int, _ done: Int) -> String {
        if n == 0 || fresh + failed == n { return "Process All" }
        if fresh == 0 { return done > 0 ? "All Processed" : "Process All" }
        return batch.count(.waiting) == 0 ? "Process \(fresh) Changed" : "Process Remaining \(fresh + failed)"
    }
    private func detail(_ n: Int, _ done: Int, _ failed: Int) -> String {
        var s = "\(done) of \(n) completed" + (failed > 0 ? ", \(failed) failed" : "")
        if batch.phase == .paused { s += batch.active > 0 ? ", finishing \(batch.active), then paused" : ", paused" }
        else if let t = batch.secondsLeft, t > 3 { s += t < 90 ? ", about \(Int(t.rounded(.up))) seconds left" : ", about \(Int((t / 60).rounded(.up))) minutes left" }
        return s
    }
    private func chip(_ t: String, _ c: Int, _ s: BatchState?) -> some View {
        let on = batch.filter == s
        return Button { batch.filter = s } label: {
            HStack(spacing: 5) { Text(t).foregroundStyle(on ? Color.tText : Color.tDim); Text("\(c)").fontWeight(.semibold).monospacedDigit().foregroundStyle(Color.tText) }
                .font(.system(size: 12)).padding(.horizontal, 10).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.tRaised : .clear)).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct BatchCard: View {
    @ObservedObject var item: BatchItem
    let selected: Bool
    let changed: Bool
    let inspect: () -> Void, retry: () -> Void, remove: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Color.white
                if let t = item.thumbnail { Image(nsImage: t).resizable().aspectRatio(contentMode: .fit).padding(9) }
            }
            .frame(height: 138)
            .overlay(alignment: .topLeading) { if item.own != nil { Text("Own settings").font(.system(size: 11)).foregroundStyle(Color.tGold).padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.tPanel.opacity(0.88))).padding(8) } }
            .overlay(alignment: .topTrailing) {
                Button(action: remove) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.tText).frame(width: 22, height: 22).background(Circle().fill(Color.tPanel.opacity(0.88))) }
                    .buttonStyle(.plain).padding(7).help("Remove from the list").accessibilityLabel("Remove \(item.name)")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.tText).lineLimit(1).truncationMode(.middle).help(item.name)
                Text(facts).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Color.tDim).lineLimit(1)
                HStack(spacing: 7) {
                    if item.state == .processing { ProgressView().controlSize(.mini) } else { Circle().fill(dot).overlay(Circle().stroke(item.state == .waiting ? Color.tDim : .clear, lineWidth: 1.5)).frame(width: 9, height: 9) }
                    Text(status).font(.system(size: 12)).foregroundStyle(item.state == .failed ? Color(red: 1, green: 0.6, blue: 0.56) : Color.tText).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if item.state == .completed { Button("Inspect", action: inspect).buttonStyle(SmallButton()) }
                    if item.state == .failed { Button("Retry", action: retry).buttonStyle(SmallButton()) }
                }.frame(minHeight: 28).padding(.top, 4)
            }.padding(12)
        }
        .background(Color.tPanel).clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(selected ? Color.tGold : Color.tLine, lineWidth: selected ? 2 : 1))
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain).accessibilityAddTraits(selected ? .isSelected : [])
    }
    private var facts: String {
        guard item.size.width > 0 else { return item.state == .failed ? "Cannot be opened" : "Reading…" }
        let s = "\(grouped(item.size.width)) × \(grouped(item.size.height)) px"
        return item.state == .completed ? s + ", \(grouped(item.doc?.art.nodeCount ?? 0)) anchors" : s
    }
    private var status: String {
        switch item.state {
        case .failed: return "Failed. " + item.error
        case .completed: return changed ? "Settings changed" : item.hand ? "Completed, edited" : "Completed"
        default: return item.state.title
        }
    }
    private var dot: Color {
        switch item.state {
        case .completed: return changed ? Color.tGold : Color(red: 0.39, green: 0.73, blue: 0.54)
        case .failed: return Color(red: 0.94, green: 0.38, blue: 0.34)
        default: return .clear
        }
    }
}

private struct BatchPanel: View {
    @ObservedObject var batch: BatchModel
    var body: some View {
        let s = batch.scopeSettings, preset = Preset.matching(s)
        ScrollView {
            VStack(spacing: 0) {
                PanelSection("Settings") {
                    ChoiceRow(items: [(false, "All files"), (true, batch.selection.isEmpty ? "Selected" : "Selected (\(batch.selection.count))")], selected: batch.editsSelection) { v in
                        if v && batch.selection.isEmpty { batch.note = "Click a file first, then give it its own settings." } else { batch.editsSelection = v }
                    }
                    Text(scope).font(.system(size: 11.5)).foregroundStyle(Color.tDim).fixedSize(horizontal: false, vertical: true)
                }
                PanelSection("Preset") {
                    ChoiceRow(items: Preset.allCases.map { ($0, $0.title) }, selected: preset) { p in batch.change { $0 = p.applied(to: $0) } }
                    Text(preset?.summary ?? "Custom settings.").font(.system(size: 11.5)).foregroundStyle(Color.tDim).fixedSize(horizontal: false, vertical: true)
                }
                PanelSection("Refinement") {
                    slider("Corner rounding", "Rounds the tips of strokes and dots. 25 is the light rounding of a cut nib, 0 leaves them pointed. Joins stay sharp.", \.cornerRounding)
                    slider("Curve smoothness", "Longer ripples along the edge count as roughness as this goes up.", \.curveSmoothness)
                    slider("Stroke straightness", "Draws strokes in one sweep and irons out wobbles, flat spots and elbows. Higher goes further. A lean or a bow is kept.", \.strokeStraightness)
                    slider("Shape preservation", "Limits how far any part of the edge may move.", \.shapePreservation)
                    slider("Anchor point optimization", "Fewer anchors as this goes up, while the curve still follows the edge.", \.anchorReduction)
                    slider("Detail preservation", "Keeps small features that stand out from the edge around them.", \.detailPreservation)
                    SwitchRow(title: "Nodes on extrema", help: RightPanel.extremaHelp, on: s.addExtrema) { v in batch.change { $0.addExtrema = v } }
                    if batch.editsSelection, batch.picked.contains(where: { $0.own != nil }) { Button("Use the Settings for All Files") { batch.clearOwn() }.buttonStyle(SmallButton()) }
                }
            }
        }
        .scrollIndicators(.never).frame(width: 286).background(Color.tPanel)
    }
    private func slider(_ t: String, _ help: String, _ k: WritableKeyPath<RefineSettings, Double>) -> LabelledSlider {
        LabelledSlider(title: t, help: help, value: batch.scopeSettings[keyPath: k], begin: {}) { v in batch.change { $0[keyPath: k] = v } }
    }
    private var scope: String {
        if batch.editsSelection { let p = batch.picked; return p.count == 1 ? "Only for \(p[0].name)." : "Only for the \(p.count) selected files." }
        let own = batch.items.filter { $0.own != nil }.count
        return own == 0 ? "For every file." : "For every file, except \(own) with \(own == 1 ? "its" : "their") own settings."
    }
}

private struct ReportView: View {
    let report: BatchModel.Report
    let close: () -> Void, clear: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(report.done == 0 ? "Nothing was exported" : "\(report.done) SVG \(report.done == 1 ? "file" : "files") exported").font(.system(size: 15, weight: .semibold))
            Text(report.place).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    list("\(report.failed.count) failed to export:", report.failed)
                    list("Renamed, because a file with that name was already there:", report.renamed)
                    list("Not exported, because they are not finished:", report.unfinished)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: report.failed.isEmpty && report.renamed.isEmpty && report.unfinished.isEmpty ? 0 : 240)
            HStack { Spacer(); Button("Clear Batch", action: clear).buttonStyle(SmallButton()); Button("Done", action: close).buttonStyle(SmallButton(prominent: true)).keyboardShortcut(.defaultAction) }
        }
        .foregroundStyle(Color.tText).padding(22).frame(width: 520).background(Color.tPanel).preferredColorScheme(.dark)
    }
    @ViewBuilder private func list(_ title: String, _ rows: [String]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 12.5))
                ForEach(rows, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(Color.tDim).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }
}
